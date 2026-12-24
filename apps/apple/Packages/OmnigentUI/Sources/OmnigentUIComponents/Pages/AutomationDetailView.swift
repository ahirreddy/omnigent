import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// The automation, launch configuration and run history.
public struct AutomationDetailView {
  fileprivate let state: AutomationDetailState
  fileprivate let actions: AutomationDetailActions

  /// Pairs an automation snapshot with its available actions.
  public init(state: AutomationDetailState, actions: AutomationDetailActions) {
    self.state = state
    self.actions = actions
  }

  /// Builds the automation detail page.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let page = AutomationDetails(frame: .zero)
    update(page, in: context)
    return page
  }

  /// Refreshes the displayed automation and its command palette actions.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    guard let page = view as? AutomationDetails else { return }
    page.show(self, in: context)
    context.pagePaletteActions(on: page) { [weak page] in
      guard let page else { return [] }
      return page.input?.paletteActions(in: page.context) ?? []
    }
  }

  fileprivate func paletteActions(in context: NativeViewContext) -> [PagePaletteAction] {
    let toggle: (@MainActor () -> Void)?
    if let set = actions.setPaused { toggle = { set(!state.isPaused) } } else { toggle = nil }
    let delete: (@MainActor () -> Void)?
    if actions.delete != nil { delete = { confirmDelete(in: context) } } else { delete = nil }
    return AutomationPaletteActions(
      id: state.id, name: state.name, paused: state.isPaused, trigger: state.isTrigger,
      editable: !state.isReadOnly && !state.isBusy, shareable: state.canShare,
      shareReason: state.shareDisabledReason, edit: actions.edit, runNow: actions.runNow,
      togglePaused: toggle, share: actions.share, delete: delete
    ).commands
  }

  private func confirmDelete(in context: NativeViewContext) {
    guard let delete = actions.delete, !state.isReadOnly, !state.isBusy else { return }
    context.confirm(
      "Delete this automation?",
      message: "“\(state.name)” stops running. Sessions it started stay.",
      accept: "Delete", destructive: true, action: delete)
  }

  fileprivate func heading(in context: NativeViewContext) -> NativeView {
    let column = NativeStack(spacing: Theme.Spacing.medium)
    if let back = actions.back {
      let link = ContentAction("Automations", symbol: "chevron.backward", in: context, action: back)
      link.explain("Back to Automations")
      column.append(NativeStack(.horizontal, views: [link.named("automation-detail-back")]))
    }
    let name = NativeStack(
      spacing: Theme.Spacing.extraSmall,
      views: [
        context.pageHeading(state.name).named("automation-detail-title")
      ])
    if let owner = state.sharedBy {
      name.append(context.formDetail("Shared by \(owner)").named("automation-detail-owner"))
    }
    let buttons = buttons(in: context)
    if context.layoutWidth == .compact {
      column.append(name)
      column.append(buttons)
    } else {
      column.append(ContentPair(name, buttons, minimumLeading: 170))
    }
    let status = NativeStack(.horizontal, spacing: Theme.Spacing.small)
    if let toggle = actions.setPaused {
      status.append(AutomationSwitch(state: state, in: context, setPaused: toggle))
    }
    let badge = inspectorBadge(
      state.isPaused ? "Paused" : "Active",
      tint: state.isPaused ? .secondary : .success, in: context)
    status.append(badge.named("automation-detail-state"))
    let schedule = contentLabel(
      state.scheduleText, font: context.font(.callout), color: .secondaryText)
    status.append(schedule.named("automation-detail-schedule"), share: 1)
    column.append(status)
    return column
  }

  private func buttons(in context: NativeViewContext) -> NativeView {
    let bar = NativeStack(.horizontal, spacing: Theme.Spacing.small)
    let enabled = context.isEnabled && !state.isBusy && !state.isReadOnly
    if state.isReadOnly
      || state.canShare && (state.shareDisabledReason != nil || actions.share != nil)
    {
      let reason = state.isReadOnly ? OwnerOnlyReason.share : state.shareDisabledReason
      let share = ContentAction(
        "Share automation", symbol: "square.and.arrow.up", iconOnly: true, in: context
      ) { actions.share?() }
      share.isEnabled = context.isEnabled && reason == nil && actions.share != nil
      share.explain(reason ?? "Share automation")
      bar.append(share.pageButton().named("automation-detail-share"))
    }
    if let edit = actions.edit {
      let button = ContentAction(
        "Edit automation", symbol: "pencil", iconOnly: true, in: context, action: edit)
      button.isEnabled = enabled
      if state.isReadOnly { button.explain(OwnerOnlyReason.edit) }
      bar.append(button.pageButton().named("automation-detail-edit"))
    }
    if actions.delete != nil {
      let button = ContentAction("Delete automation", symbol: "trash", iconOnly: true, in: context)
      { confirmDelete(in: context) }
      button.isEnabled = enabled
      if state.isReadOnly { button.explain(OwnerOnlyReason.delete) }
      bar.append(button.pageButton().named("automation-detail-delete"))
    }
    if let run = actions.runNow, !state.isTrigger {
      if state.isBusy { bar.append(inspectorSpinner()) }
      let button = ContentAction(
        state.isBusy ? "In progress" : "Run now", symbol: state.isBusy ? nil : "play.fill",
        in: context, action: run)
      button.isEnabled = enabled
      if state.isReadOnly { button.explain(OwnerOnlyReason.runNow) }
      bar.append(button.pageButton(primary: true).named("automation-detail-run-now"))
    }
    return bar
  }

  fileprivate func origin(_ title: String, in context: NativeViewContext) -> NativeView {
    let section = NativeStack(
      spacing: Theme.Spacing.small, views: [context.formHeading("Starts from")])
    if let id = state.startsFromSessionID, let open = actions.openSession {
      let link = ContentAction(title, in: context) { open(id) }
      section.append(NativeStack(.horizontal, views: [link.named("automation-detail-starts-from")]))
      section.append(context.formDetail("Each run starts with a copy of this session’s history."))
    } else {
      section.append(context.formDetail(title).named("automation-detail-starts-from"))
    }
    return section
  }

  fileprivate func configuration(in context: NativeViewContext) -> NativeView {
    let grid = context.pageGrid(
      state.configuration, columns: 2, spacing: Theme.Spacing.large
    ) { field in
      let item = NativeStack(
        spacing: Theme.Spacing.tiny,
        views: [
          context.formDetail(field.label), reviewText(field.value, font: context.font(.body)),
        ])
      item.describeContent("\(field.label), \(field.value)")
      return item.named("automation-detail-config-\(field.label)")
    }
    if let note = state.configurationNote { grid.append(context.formDetail(note)) }
    return grid
  }
}

private final class AutomationDetails: AdaptivePage {
  private(set) var input: AutomationDetailView?
  private let page = PageColumn(spacing: Theme.Spacing.extraLarge)
  private let expanded = NativeValue.local(false)
  private let rows = RequestCardList<AutomationRunContent>(frame: .zero)
  private let divider = contentDivider()
  private let history = NativeStack(spacing: Theme.Spacing.small)

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(NativeScrollPane(content: page))
    rows.identify("automation-detail-runs")
  }

  func show(_ input: AutomationDetailView, in context: NativeViewContext) {
    if self.input?.state.id != input.state.id { expanded.value = false }
    self.input = input
    show(in: context)
  }

  override func render() {
    guard let input else { return }
    let state = input.state
    page.applyGutter(in: context)
    page.fields.backdrop = ThemeBackdrop(.canvas, in: context)
    var views = [input.heading(in: context)]
    if let message = state.actionError {
      views.append(
        AutomationErrorBanner(
          message: message, actionTitle: "Dismiss", action: input.actions.dismissError
        )
        .makeView(in: context))
    }
    if let title = state.startsFrom { views.append(input.origin(title, in: context)) }
    let text = state.prompt.isEmpty && state.startsFrom != nil ? "None" : state.prompt
    views.append(
      NativeStack(
        spacing: Theme.Spacing.small,
        views: [
          context.formHeading(state.promptTitle),
          reviewText(text, font: context.font(.body)).named("automation-detail-prompt"),
        ]))
    views.append(
      contentDisclosure(
        "Configuration", identifier: "automation-detail-configuration",
        expanded: expanded, in: context
      ) { [context] in input.configuration(in: context) })
    views.append(divider)
    showRuns(input)
    views.append(history)
    page.fields.setViews(views)
  }

  private func showRuns(_ input: AutomationDetailView) {
    let state = input.state
    var views = [context.formHeading("Runs")]
    if state.showsSessionCostNote {
      views.append(
        context.formDetail(
          "Session cost is each session’s current recorded total. Runs sharing a session show the same total. Separate sub-agent sessions are excluded."
        ))
    }
    if state.isLoadingRuns {
      views.append(
        AutomationLoadingRow(title: "Loading runs…", verticalPadding: Theme.Spacing.extraLarge)
          .makeView(in: context))
    } else if let error = state.runsError {
      let notice = AutomationErrorBanner(
        message: "Couldn’t load run history.", detail: error,
        actionTitle: "Retry", action: input.actions.retry
      ).makeView(in: context)
      views.append(notice.named("automation-detail-runs-error"))
    } else if state.runs.isEmpty {
      views.append(context.formDetail("No runs yet.").named("automation-detail-runs-empty"))
    } else {
      rows.show(
        state.runs, make: { AutomationRunContent(frame: .zero) },
        update: { view, run in
          let actions = input.actions
          let open: (@MainActor () -> Void)?
          if let id = run.sessionID, let navigate = actions.openSession {
            open = { navigate(id) }
          } else {
            open = nil
          }
          let model = AutomationRunRowView(
            run: run, open: open, openPullRequest: actions.openPullRequest,
            taskActions: actions.runTasks)
          view.show(model, in: context)
        })
      views.append(rows)
    }
    history.setViews(views)
  }
}

private final class AutomationSwitch: NativeSlot {
  #if os(macOS)
    private let toggle = NSSwitch()
  #else
    private let toggle = UISwitch()
  #endif
  private let setPaused: @MainActor (Bool) -> Void

  init(
    state: AutomationDetailState, in context: NativeViewContext,
    setPaused: @escaping @MainActor (Bool) -> Void
  ) {
    self.setPaused = setPaused
    super.init(frame: .zero)
    toggle.describeContent(state.isPaused ? "Resume automation" : "Pause automation")
    toggle.identify("automation-detail-active")
    toggle.isEnabled = context.isEnabled && !state.isReadOnly && !state.isBusy
    if state.isReadOnly {
      toggle.explain(state.isPaused ? OwnerOnlyReason.resume : OwnerOnlyReason.pause)
    }
    #if os(macOS)
      toggle.state = state.isPaused ? .off : .on
      toggle.controlSize = .small
      toggle.target = self
      toggle.action = #selector(changed)
    #else
      toggle.isOn = !state.isPaused
      toggle.addTarget(self, action: #selector(changed), for: .valueChanged)
    #endif
    content = toggle
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  @objc private func changed() {
    #if os(macOS)
      setPaused(toggle.state != .on)
    #else
      setPaused(!toggle.isOn)
    #endif
  }
}

// MARK: - AutomationRunRowView

/// A run opens its session. Pull requests and task controls have their own hit regions.
struct AutomationRunRowView {
  let run: AutomationRunRow
  let open: (@MainActor () -> Void)?
  var openPullRequest: (@MainActor (URL) -> Void)?
  var taskActions = WorkflowDetailActions()

  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let view = AutomationRunContent(frame: .zero)
    view.show(self, in: context)
    return view
  }

  fileprivate var tasks: WorkflowRunRowState? { run.tasks.flatMap { $0.steps.isEmpty ? nil : $0 } }

  fileprivate func header(in context: NativeViewContext) -> NativeView {
    let compact = context.layoutWidth == .compact
    let bar = NativeStack(
      compact ? .vertical : .horizontal, spacing: compact ? 0 : Theme.Spacing.small,
      alignment: compact ? .fill : .start)
    let row = NativeStack(
      .horizontal, spacing: Theme.Spacing.medium, insets: .init(Theme.Spacing.small),
      alignment: run.failureReason == nil ? .center : .start)
    row.append(SizedContent(indicator(in: context), width: 20, height: 20))
    row.append(summary(in: context), share: 1)
    if let open {
      let button = PressableContent(row, label: run.timestamp, in: context, action: open)
      button.button.identify("automation-run-\(run.id)")
      bar.append(button, share: compact ? 0 : 1)
    } else {
      bar.append(row.named("automation-run-\(run.id)"), share: compact ? 0 : 1)
    }
    let controls = NativeStack(
      .horizontal, spacing: Theme.Spacing.small,
      insets: .init(
        top: compact ? 0 : Theme.Spacing.small, leading: compact ? 40 : 0,
        trailing: Theme.Spacing.small))
    let summary = run.pullRequestSummary.flatMap { run.pullRequests.isEmpty ? nil : $0 }
    if let summary { controls.append(pullRequests(summary, in: context)) }
    if let tasks {
      controls.append(WorkflowRunControls(run: tasks, actions: taskActions).makeView(in: context))
    }
    if summary != nil || tasks != nil { bar.append(controls) }
    return bar
  }

  private func summary(in context: NativeViewContext) -> NativeView {
    let font = context.font(.callout)
    var values: [NativeView] = [contentLabel(run.timestamp, font: font)]
    if let duration = run.duration {
      values.append(contentLabel(duration, font: font, color: .secondaryText))
    }
    if let cost = run.sessionCost {
      values.append(
        contentLabel(cost, font: font, color: .secondaryText).named("automation-run-cost-\(run.id)")
      )
    }
    if let label = run.statusLabel, !run.needsApproval {
      values.append(contentLabel(label, font: font, color: .secondaryText))
    }
    let line = FlowLayout(spacing: Theme.Spacing.small, views: values)
    let text = NativeStack(spacing: Theme.Spacing.tiny, views: [line])
    let warning = Theme.warning.resolve(in: context)
    if run.needsApproval {
      text.append(
        contentLabel("Session needs approval · Open to review", font: font, color: warning)
          .named("automation-run-approval-\(run.id)"))
    }
    if let status = run.statusText {
      let label = contentLabel(
        "\(status.label): \(status.text)", font: font,
        color: status.isFailure ? warning : .secondaryText, lines: 1)
      label.explain(status.text)
      text.append(label.named("automation-run-status-text-\(run.id)"))
    }
    if let reason = run.failureReason {
      let prefix = run.failureStage.map { "\($0) · " } ?? ""
      text.append(contentLabel(prefix + reason, font: font, color: .secondaryText))
    }
    return text
  }

  private func pullRequests(_ summary: String, in context: NativeViewContext) -> NativeView {
    let button = contentMenu(summary, symbol: "arrow.triangle.pull", iconOnly: false, in: context) {
      run.pullRequests.map { item in
        let subtitle = "\(item.status) · \(item.repository) · \(item.origin)"
        return .action(
          .init(title: "\(item.number) \(item.title) — \(subtitle)") { openPullRequest?(item.url) })
      }
    }
    button.describeContent("\(summary). Show pull requests")
    return button.named("automation-run-prs-\(run.id)")
  }

  private func indicator(in context: NativeViewContext) -> NativeView {
    let view: NativeView
    let label: String
    switch run.indicator {
    case .failed:
      view = contentIcon("exclamationmark.triangle.fill", color: .systemRed)
      label = "Failed"
    case .skipped:
      view = contentIcon("calendar.badge.minus")
      label = "Skipped"
    case .inFlight:
      view = inspectorSpinner(compact: true)
      label = "In progress"
    case .sessionRunning:
      view = inspectorSpinner(compact: true)
      label = "Session still running"
    case .unread:
      view = contentIcon("circle.fill", size: 8, color: Theme.unread.resolve(in: context))
      label = "Unread"
    case .completed, .queued:
      view = contentIcon(
        "circle.fill", size: 8, color: NativeColor.secondaryText.withAlphaComponent(0.4))
      label = run.indicator == .completed ? "Completed" : "Queued"
    }
    view.explain(label)
    view.describeContent(label)
    return view
  }
}

final class AutomationRunContent: NativeSlot {
  private let body = NativeStack()
  private let strip = NativeSlot()
  private let highlight = NativeSlot()
  private let hover = NativeSlot()
  private var highlighted = false
  private var opensSession = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    let background = NativeLayoutView(frame: .zero)
    background.addSubview(highlight)
    background.addSubview(hover)
    body.backdrop = background
    content = body
    hover.isHidden = true
    #if os(macOS)
      addTrackingArea(
        NSTrackingArea(
          rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseEnteredAndExited],
          owner: self))
    #endif
  }

  func show(_ model: AutomationRunRowView, in context: NativeViewContext) {
    let run = model.run
    opensSession = model.open != nil
    var views = [model.header(in: context)]
    if run.failureReason != nil, let detail = run.errorDetail {
      let text = reviewText(detail, font: context.font(.callout), color: .secondaryText)
      text.identify("automation-run-detail-\(run.id)")
      views.append(
        NativeStack(
          insets: .init(
            leading: 40, bottom: Theme.Spacing.small,
            trailing: Theme.Spacing.medium), views: [text]))
    }
    if let tasks = model.tasks {
      let config = WorkflowRunStrip(run: tasks, actions: model.taskActions)
      if let mounted = strip.content {
        config.update(mounted, in: context)
      } else {
        strip.content = config.makeView(in: context)
      }
      let padded = NativeStack(
        insets: .init(
          leading: 40, bottom: Theme.Spacing.small,
          trailing: Theme.Spacing.medium), views: [strip])
      views.append(padded)
    } else {
      strip.content = nil
    }
    body.setViews(views)
    hover.content = ThemeBackdrop(.card(tint: .hover), in: context, radius: Theme.Radius.medium)
    highlight.content = ThemeBackdrop(
      .card(tint: .warning.opacity(0.18)), in: context, radius: Theme.Radius.medium)
    setHighlighted(run.isHighlighted, animate: !context.accessibilityReduceMotion)
  }

  private func setHighlighted(_ active: Bool, animate: Bool) {
    let fade = highlighted && !active && animate
    highlighted = active
    #if os(macOS)
      if fade {
        NSAnimationContext.runAnimationGroup { animation in
          animation.duration = 1.2
          highlight.animator().alphaValue = 0
        }
      } else {
        highlight.alphaValue = active ? 1 : 0
      }
    #else
      UIView.animate(withDuration: fade ? 1.2 : 0) { self.highlight.alpha = active ? 1 : 0 }
    #endif
  }

  #if os(macOS)
    override func mouseEntered(with event: NSEvent) { hover.isHidden = !opensSession }
    override func mouseExited(with event: NSEvent) { hover.isHidden = true }
  #endif
}

// MARK: - AutomationShareSheet

/// "Share this automation" or "Share this workflow": the people and groups it is shared with,
/// at Read access only, as the web's dialog for an automation or a workflow.
nonisolated public struct AutomationShareState: Hashable, Sendable {
  /// What is shared.
  public enum Subject: Hashable, Sendable {
    /// An automation: each run's session goes to the people below.
    case automation
    /// A saved workflow: they may view, run and copy it.
    case workflow
  }

  /// One grantee.
  public struct Person: Hashable, Sendable, Identifiable {
    /// The id or email sent to the server.
    public var id: String
    /// Their name; the id follows when it differs.
    public var name: String

    /// Creates a person.
    public init(id: String, name: String) {
      self.id = id
      self.name = name
    }
  }

  /// Who it is shared with.
  public var people: [Person]
  /// The automation continues one session, whose shares the list replaces on each run.
  public var continuesSession: Bool
  /// The list is being read.
  public var isLoading: Bool
  /// A change is in flight.
  public var isSaving: Bool
  /// Why the list could not be read or the last change failed.
  public var errorMessage: String?
  /// What is shared.
  public var subject: Subject

  /// Creates the state.
  public init(
    people: [Person] = [], continuesSession: Bool = false, isLoading: Bool = false,
    isSaving: Bool = false, errorMessage: String? = nil, subject: Subject = .automation
  ) {
    self.subject = subject
    self.people = people
    self.continuesSession = continuesSession
    self.isLoading = isLoading
    self.isSaving = isSaving
    self.errorMessage = errorMessage
  }
}

/// The automation share sheet.
public struct AutomationShareSheet {
  fileprivate let state: AutomationShareState
  fileprivate let add: @MainActor (String) -> Void
  fileprivate let remove: @MainActor (String) -> Void
  fileprivate let done: @MainActor () -> Void

  /// Creates the sheet.
  /// - Parameters:
  ///   - state: The grants.
  ///   - add: Share with a person or group.
  ///   - remove: Stop sharing with one.
  ///   - done: Close.
  public init(
    state: AutomationShareState, add: @escaping @MainActor (String) -> Void,
    remove: @escaping @MainActor (String) -> Void, done: @escaping @MainActor () -> Void
  ) {
    self.state = state
    self.add = add
    self.remove = remove
    self.done = done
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
    let explanation = NativeStack(
      spacing: Theme.Spacing.small,
      views: [
        contentLabel(model.explanation, font: context.font(.body), color: .secondaryText)
      ])
    if state.continuesSession {
      explanation.append(
        context.formDetail(
          "Sharing it replaces the shares on the session it continues with this list, including people added there by hand, even at Edit or Manage. The owner and General access are kept."
        ))
    }
    descriptionBox.content = explanation
    people.content = list(model, in: context)
    error.content = state.errorMessage.map {
      reviewText($0, font: context.font(.body), color: .systemRed)
    }
    error.isHidden = state.errorMessage == nil
    let bar = InspectorFormSheet.strip()
    bar.appendSpace()
    bar.append(
      InspectorFormSheet.action(
        "Done", id: "automation-share-done", primary: true,
        in: context, perform: model.done))
    sheet.actions.content = bar
    editor?.setEditable(context.isEnabled && !state.isSaving)
    validation.bind { [person] in
      person.value.trimmingCharacters(in: .whitespacesAndNewlines)
    } update: { [weak self] text in
      self?.add?.isEnabled = context.isEnabled && !state.isSaving && !text.isEmpty
    }
    invalidateMeasurement()
  }

  private func prepare(in context: NativeViewContext) {
    let field = ContentField("alice@example.com", text: person, in: context)
    field.identifyEditor("automation-share-add-person")
    field.setVerbatim()
    field.field.describeContent("Add people")
    #if os(iOS)
      field.field.textContentType = .emailAddress
      field.field.keyboardType = .emailAddress
    #endif
    field.onSubmit = { [weak self] in self?.submit() }
    let button = ContentAction("Add", in: context) { [weak self] in self?.submit() }
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.small)
    row.append(field, share: 1)
    row.append(button.pageButton().named("automation-share-add"))
    sheet.fields.append(descriptionBox)
    sheet.fields.append(context.formSection("People", views: [people, row]))
    sheet.fields.append(error)
    editor = field
    add = button
  }

  private func list(_ model: AutomationShareSheet, in context: NativeViewContext) -> NativeView {
    let stack = NativeStack(spacing: Theme.Spacing.small)
    if model.state.isLoading {
      stack.append(
        AutomationLoadingRow(title: "Loading…", verticalPadding: 0).makeView(in: context))
    } else if model.state.people.isEmpty {
      stack.append(context.formDetail("No grants yet."))
    }
    for person in model.state.people {
      let row = NativeStack(.horizontal, spacing: Theme.Spacing.small)
      row.append(AuthorAvatar(name: person.name).makeView(in: context))
      let identity = NativeStack(
        spacing: Theme.Spacing.tiny, views: [contentLabel(person.name, font: context.font(.body))])
      if person.name != person.id { identity.append(context.formDetail(person.id)) }
      row.append(identity, share: 1)
      row.append(context.formDetail("Read"))
      let remove = ContentAction(
        "Remove access", symbol: "xmark.circle", iconOnly: true, in: context
      ) {
        model.remove(person.id)
      }
      row.append(remove.named("automation-share-remove-\(person.id)"))
      stack.append(row)
    }
    return stack
  }

  private func submit() {
    guard let input, !input.state.isSaving,
      !person.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else {
      return
    }
    input.add(person.value)
    person.value = ""
  }
}
