import Foundation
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
    let toggle: (@MainActor () -> Void)? =
      if let set = actions.setPaused { { set(!state.isPaused) } } else { nil }
    let delete: (@MainActor () -> Void)? =
      if actions.delete != nil { { confirmDelete(in: context) } } else { nil }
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
    let name = vCol(
      Theme.Spacing.extraSmall,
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
    let status = hRow([
      toggle,
      inspectorBadge(
        state.isPaused ? "Paused" : "Active", tint: state.isPaused ? .secondary : .success,
        in: context
      ).named("automation-detail-state"),
    ])
    status.append(context.muted(state.scheduleText).named("automation-detail-schedule"), share: 1)
    let compact = context.layoutWidth == .compact
    return vCol(
      Theme.Spacing.medium,
      [
        actions.back.map {
          context.backRow("Automations", id: "automation-detail-back", action: $0)
        }, compact ? name : ContentPair(name, controls, minimumLeading: 170),
        compact ? controls : nil, status,
      ])
  }
  private func buttons(in context: NativeViewContext) -> NativeView {
    let enabled = !state.isBusy && !state.isReadOnly
    let shareReason = state.isReadOnly ? OwnerOnlyReason.share : state.shareDisabledReason
    let showShare =
      state.isReadOnly
      || state.canShare && (state.shareDisabledReason != nil || actions.share != nil)
    return hRow([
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
      return vCol([
        context.formHeading("Starts from"),
        hRow([context.button(title, id: "automation-detail-starts-from") { open(id) }]),
        context.formDetail("Each run starts with a copy of this session’s history."),
      ])
    }
    return vCol([
      context.formHeading("Starts from"),
      context.formDetail(title).named("automation-detail-starts-from"),
    ])
  }
  fileprivate func configuration(in context: NativeViewContext) -> NativeView {
    let grid = context.pageGrid(state.configuration, columns: 2, spacing: Theme.Spacing.large) {
      field in
      let item = vCol(
        Theme.Spacing.tiny,
        [
          context.formDetail(field.label), reviewText(field.value, font: context.font(.body)),
        ])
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
  private let (divider, history) = (contentDivider(), vCol())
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
      vCol([
        context.formHeading(state.promptTitle),
        reviewText(text, font: context.font(.body)).named("automation-detail-prompt"),
      ]),
      contentDisclosure(
        "Configuration", identifier: "automation-detail-configuration", expanded: expanded,
        in: context
      ) { [context] in input.configuration(in: context) }, divider, history,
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
        state.runs, make: { AutomationRunContent() },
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
        ) : nil, body,
    ])
  }
}
final class AutomationRunContent: NativeSlot {
  private let body = NativeStack()
  private let (strip, highlight, hover) = (NativeSlot(), NativeSlot(), NativeSlot())
  private var hoverTracker: NativeHoverTracker?
  private var (highlighted, opensSession) = (false, false)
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
      (strip.content, stripView) = (nil, nil)
    }
    body.set([
      header(
        run: run, open: open, openPullRequest: openPullRequest, tasks: tasks,
        taskActions: taskActions, in: context), errorView, stripView,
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
          .item(
            "\(item.number) \(item.title) — \(item.status) · \(item.repository) · \(item.origin)"
          ) { openPullRequest?(item.url) }
        }
      }
      menu.describeContent("\(prSummary). Show pull requests")
      return menu.named("automation-run-prs-\(run.id)")
    }
    if prMenu != nil || tasks != nil {
      bar.append(
        hRow(
          insets: .init(
            top: compact ? 0 : Theme.Spacing.small, leading: compact ? 40 : 0,
            trailing: Theme.Spacing.small),
          [prMenu, tasks.map { workflowRunControls(run: $0, actions: taskActions, in: context) }]))
    }
    return bar
  }
  private func summary(_ run: AutomationRunRow, in context: NativeViewContext) -> NativeView {
    let values: [NativeView] = [
      context.text(run.timestamp, style: .callout),
      run.duration.map { context.muted($0) },
      run.sessionCost.map { context.muted($0).named("automation-run-cost-\(run.id)") },
      !run.needsApproval ? run.statusLabel.map { context.muted($0) } : nil,
    ].compactMap(\.self)
    let warning = Theme.warning.resolve(in: context)
    let statusView = run.statusText.map { status -> NativeView in
      let label = context.text(
        "\(status.label): \(status.text)", style: .callout,
        color: status.isFailure ? warning : .secondaryText, lines: 1)
      label.explain(status.text)
      return label.named("automation-run-status-text-\(run.id)")
    }
    return vCol(
      Theme.Spacing.tiny,
      [
        FlowLayout(spacing: Theme.Spacing.small, views: values),
        run.needsApproval
          ? context.text("Session needs approval · Open to review", style: .callout, color: warning)
            .named("automation-run-approval-\(run.id)") : nil, statusView,
        run.failureReason.map { reason in
          let prefix = run.failureStage.map { "\($0) · " } ?? ""
          return context.muted(prefix + reason)
        },
      ])
  }
  private func indicator(_ kind: AutomationRunRow.Indicator, in context: NativeViewContext)
    -> NativeView
  {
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
  ) { (self.state, self.add, self.remove, self.done) = (state, add, remove, done) }
  /// Creates the read-access controls for an automation or workflow.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let page = AutomationShareContent()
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
  private let (sheet, person) = (InspectorFormSheet(), NativeValue.local(""))
  private var (input, editor): (AutomationShareSheet?, ContentField?) = (nil, nil)
  private var add: ContentAction?
  private let validation = NativeObservation()
  private let (people, error, descriptionBox) = (NativeSlot(), NativeSlot(), NativeSlot())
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
    descriptionBox.content = vCol([
      context.muted(model.explanation, style: .body),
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
      context.cardSection("People", [people, NativeStack.spread(field, [button])]), error,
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
        vCol(
          Theme.Spacing.tiny,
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
        ], spacing: Theme.Spacing.small, alignment: .center)
    }
    return vCol([status] + rows)
  }
  private func submit() {
    guard let input, !input.state.isSaving, !person.value.trimmed.isEmpty else { return }
    input.add(person.value)
    person.value = ""
  }
}
struct AutomationCardRegion: NativeControlConfiguration {
  typealias Coordinator = Void
  typealias Control = AutomationCards
  let rows: [AutomationRow]
  let actions: (AutomationRow) -> AutomationCardActions
  func makeControl(context: Context) -> AutomationCards { AutomationCards() }
  func refresh(_ view: AutomationCards, context: Context) {
    view.show(self, environment: context.environment)
  }
  func measure(_ proposal: ControlSizeLimit, control view: AutomationCards, context: Context)
    -> CGSize?
  {
    proposal.width.map {
      CGSize(
        width: $0,
        height: CGFloat(rows.count) * AutomationCardView.height
          + CGFloat(max(0, rows.count - 1)) * Theme.Spacing.small)
    }
  }
}
final class AutomationCards: NativeLayoutView {
  private var region: AutomationCardRegion?
  private var environment = NativeViewContext()
  private var hosts: [String: AutomationCardView] = [:]
  private var drawnRange: Range<Int>?
  private var drawnSize: CGSize = .zero
  func show(_ next: AutomationCardRegion, environment: NativeViewContext) {
    (region, self.environment) = (next, environment)
    arrangeCards(refresh: true)
  }
  override init(frame: CGRect) {
    super.init(frame: frame)
    attachmentDidChange = { [weak self] _ in self?.observeViewport() }
  }
  override func arrange(in rect: CGRect) {
    observeViewport()
    arrangeCards()
  }
  #if os(macOS)
    private weak var clip: NSClipView?
    private func observeViewport() {
      let next = isAttachedToWindow ? enclosingScrollView?.contentView : nil
      guard next !== clip else { return }
      let center = NotificationCenter.default
      if let clip {
        center.removeObserver(self, name: NSView.boundsDidChangeNotification, object: clip)
      }
      clip = next
      if let next {
        next.postsBoundsChangedNotifications = true
        center.addObserver(
          self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification,
          object: next)
      }
    }
    @objc private func scrolled() { arrangeCards() }
    private var viewport: CGRect? { clip.map { convert($0.bounds, from: $0) } }
  #else
    private weak var scroll: UIScrollView?
    private var position: NSKeyValueObservation?
    private func observeViewport() {
      var ancestor = superview
      while let view = ancestor, !(view is UIScrollView) { ancestor = view.superview }
      let next = isAttachedToWindow ? ancestor as? UIScrollView : nil
      guard next !== scroll else { return }
      scroll = next
      position = next?.observe(\.bounds) { [weak self] _, _ in
        MainActor.assumeIsolated { self?.arrangeCards() }
      }
    }
    private var viewport: CGRect? { scroll.map { convert($0.bounds, from: $0) } }
  #endif
  private func arrangeCards(refresh: Bool = false) {
    guard let region, !region.rows.isEmpty, let viewport, bounds.width > 0, bounds.height > 0 else {
      return
    }
    let gap = Theme.Spacing.small
    let pitch = (bounds.height + gap) / CGFloat(region.rows.count)
    let visible = viewport.intersection(bounds)
    let range: Range<Int>
    if environment.accessibilityVoiceOverEnabled || environment.accessibilitySwitchControlEnabled {
      range = region.rows.indices
    } else if visible.isEmpty {
      range = 0..<0
    } else {
      let start = max(0, Int((visible.minY / pitch).rounded(.down)) - 1)
      range = start..<min(region.rows.count, Int((visible.maxY / pitch).rounded(.up)) + 1)
    }
    guard refresh || range != drawnRange || drawnSize != bounds.size else { return }
    (drawnSize, drawnRange) = (bounds.size, range)
    let wanted = Set(region.rows[range].map(\.id))
    var (spare, indices) = ([AutomationCardView](), Array(range))
    for (id, card) in hosts where !wanted.contains(id) {
      if card.containsFocusedResponder, let index = region.rows.firstIndex(where: { $0.id == id }) {
        indices.append(index)
      } else {
        hosts[id] = nil
        spare.append(card)
      }
    }
    for index in indices {
      let row = region.rows[index]
      let existing = hosts[row.id]
      let card = existing ?? spare.popLast() ?? addCard()
      if existing == nil || refresh {
        card.show(row: row, actions: region.actions(row), rightToLeft: environment.isRightToLeft)
      }
      card.place(x: 0, y: CGFloat(index) * pitch, width: bounds.width, height: pitch - gap)
      hosts[row.id] = card
    }
    for card in spare { card.removeFromSuperview() }
  }
  private func addCard() -> AutomationCardView {
    let view = AutomationCardView(frame: .zero)
    addSubview(view)
    return view
  }
}
struct AutomationCardActions {
  var edit: (@MainActor () -> Void)?
  var togglePaused: (@MainActor () -> Void)?
  var runNow: (@MainActor () -> Void)?
  var delete: (@MainActor () -> Void)?
  var share: (@MainActor () -> Void)?
  var clone: (@MainActor () -> Void)?
  var offersClone = false
  var openLastRun: (@MainActor () -> Void)?
  var open: (@MainActor () -> Void)?
  func menuItems(for row: AutomationRow) -> [NativeMenuItem] {
    var items: [NativeMenuItem] = []
    func append(
      _ id: String, _ title: String, _ symbol: String, _ action: (@MainActor () -> Void)?,
      ownerOnly: String, disabledReason: String? = nil
    ) {
      let reason = row.isReadOnly ? ownerOnly : disabledReason
      guard reason != nil || action != nil else { return }
      let destructive = id == "delete"
      items.append(
        NativeMenuItem(
          title: String(localized: String.LocalizationValue(title)), symbol: symbol,
          identifier: "automation-\(id)", isEnabled: reason == nil && action != nil,
          isDestructive: destructive, help: reason, separatorBefore: destructive,
          perform: { if reason == nil { action?() } }))
    }
    if !row.isTrigger {
      append("run", "Run now", "play", runNow, ownerOnly: OwnerOnlyReason.runNow)
    }
    append("edit", "Edit", "pencil", edit, ownerOnly: OwnerOnlyReason.edit)
    append(
      "share", "Share", "square.and.arrow.up", share, ownerOnly: OwnerOnlyReason.share,
      disabledReason: row.shareDisabledReason)
    if offersClone {
      append("clone", "Clone", "plus.square.on.square", clone, ownerOnly: OwnerOnlyReason.clone)
    }
    append(
      row.isPaused ? "resume" : "pause", row.isPaused ? "Resume" : "Pause",
      row.isPaused ? "play.circle" : "pause", togglePaused,
      ownerOnly: row.isPaused ? OwnerOnlyReason.resume : OwnerOnlyReason.pause)
    if let openLastRun, !row.isReadOnly {
      items.append(
        NativeMenuItem(
          title: String(localized: "Open last run"), symbol: "arrow.up.forward.app",
          identifier: "automation-last", perform: openLastRun))
    }
    append("delete", "Delete", "trash", delete, ownerOnly: OwnerOnlyReason.delete)
    return items
  }
}
enum OwnerOnlyReason {
  private static func owner(_ verb: String) -> String {
    "Only the automation\u{2019}s owner can \(verb) it."
  }
  static let runNow = owner("run")
  static let edit = owner("edit")
  static let share = owner("share")
  static let clone = owner("clone")
  static let pause = owner("pause")
  static let resume = owner("resume")
  static let delete = owner("delete")
}
enum AutomationStyle {
  static let cardRadius: CGFloat = 10
  static func gutter(_ layout: LayoutWidth) -> CGFloat {
    layout == .compact ? Theme.Spacing.large : Theme.Spacing.extraLarge
  }
  static func brandColor(_ source: String) -> NativeColor {
    switch source {
    case "jira": .systemBlue
    case "slack": .systemPurple
    case "linear": .systemIndigo
    case "pagerduty": .systemGreen
    default: .primaryText
    }
  }
  static func card(in context: NativeViewContext, highlighted: Bool = false) -> ThemeBackdrop {
    ThemeBackdrop(
      .card(tint: highlighted ? .hover : nil, stroke: .border), in: context, radius: cardRadius)
  }
  static func confirmDelete(
    name: String, in context: NativeViewContext, action: @escaping @MainActor () -> Void
  ) {
    context.confirm(
      "Delete this automation?", message: "“\(name)” stops running. Sessions it started stay.",
      accept: "Delete", destructive: true, action: action)
  }
}
struct AutomationPaletteActions {
  let id: String
  let name: String
  let paused: Bool
  let trigger: Bool
  let editable: Bool
  let shareable: Bool
  let shareReason: String?
  let edit: (@MainActor () -> Void)?
  let runNow: (@MainActor () -> Void)?
  let togglePaused: (@MainActor () -> Void)?
  let share: (@MainActor () -> Void)?
  var clone: (@MainActor () -> Void)?
  var delete: (@MainActor () -> Void)?
  var commands: [PagePaletteAction] {
    let quoted = "“\(name)”"
    return [
      command("run", "Run \(quoted) now", "play.fill", trigger ? nil : runNow),
      command("edit", "Edit \(quoted)…", "pencil", edit),
      command(
        "share", "Share \(quoted)…", "square.and.arrow.up", share, reason: shareReason,
        enabled: shareable && shareReason == nil),
      command("clone", "Clone \(quoted)", "plus.square.on.square", clone),
      command(
        paused ? "resume" : "pause", paused ? "Resume \(quoted)" : "Pause \(quoted)",
        paused ? "play.circle" : "pause.circle", togglePaused),
      command("delete", "Delete \(quoted)…", "trash", delete),
    ].compactMap(\.self)
  }
  private func command(
    _ verb: String, _ title: String, _ symbol: String, _ action: (@MainActor () -> Void)?,
    reason: String? = nil, enabled: Bool = true
  ) -> PagePaletteAction? {
    action.map {
      PagePaletteAction(
        "\(verb)-\(id)", title, symbol: symbol, detail: reason ?? "Automation",
        enabled: editable && enabled, run: $0)
    }
  }
}
final class AutomationCardView: NativeBlurSurface {
  let title = NativeLabel(font: AutomationCardView.titleFont, lines: 1)
  let detail = NativeLabel(font: AutomationCardView.detailFont, secondary: true, lines: 1)
  let menuButton = NativeMenuButton()
  let warning = NativeIcon(
    symbol: "exclamationmark.triangle.fill", pointSize: 10, tintColor: .systemRed)
  let paused = NativeLabel(
    String(localized: "Paused"), font: AutomationCardView.pausedFont, secondary: true, lines: 1)
  let activity = NativeSpinner(size: .small, spinning: false)
  private let hoverOverlay = NativeView(frame: .zero)
  private var (hoverTracker, row): (NativeHoverTracker?, AutomationRow?) = (nil, nil)
  private var (actions, isHovered) = (AutomationCardActions(), false)
  var rightToLeft = false
  static var titleFont: NativeFont { .preferredFont(forTextStyle: .headline) }
  static var detailFont: NativeFont { .preferredFont(forTextStyle: .subheadline) }
  static var pausedFont: NativeFont {
    platformValue(
      mac: .systemFont(ofSize: 11, weight: .medium), ios: .preferredFont(forTextStyle: .caption1))
  }
  static var height: CGFloat {
    max(Theme.Control.target, titleFont.lineHeight + Theme.Spacing.tiny + detailFont.lineHeight)
      + 2 * Theme.Spacing.medium
  }
  init(frame: CGRect = .zero) {
    super.init(style: .popover, cornerRadius: AutomationStyle.cardRadius)
    if frame != .zero { self.frame = frame }
    hoverOverlay.setInteractionEnabled(false)
    hoverOverlay.isHidden = true
    contentView.addSubview(hoverOverlay)
    configurePlatform()
    for child in [title, detail, menuButton] as [NativeView] { contentView.addSubview(child) }
    let menuTitle = String(localized: "Actions")
    menuButton.show(menuTitle, symbol: "ellipsis.circle", iconOnly: true, help: menuTitle)
    menuButton.items = { [weak self] in self?.menuItems() ?? [] }
    let failure = String(localized: "Last run failed")
    warning.setToolTip(failure)
    warning.configureAccessibility(label: failure, role: .image, isElement: true)
    paused.align(.center)
    attachContextMenu { [weak self] in self?.menuItems() ?? [] }
    hoverTracker = onHover { [weak self] in self?.applyHover($0) }
    onAppearanceChange { [weak self] in self?.applyColors() }
    applyColors()
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
  func show(row: AutomationRow, actions: AutomationCardActions, rightToLeft: Bool) {
    self.actions = actions
    let changed = self.row != row || self.rightToLeft != rightToLeft
    syncPrimaryAccess(row: row)
    guard changed else { return }
    (self.row, self.rightToLeft) = (row, rightToLeft)
    let alignment: NSTextAlignment = rightToLeft ? .right : .left
    title.align(alignment)
    detail.align(alignment)
    (title.value, detail.value) = (row.name, row.subtitle)
    title.configureAccessibility(label: row.name)
    detail.identify("automation-schedule-\(row.id)")
    warning.identify("automation-failed-\(row.id)")
    paused.identify("automation-paused-\(row.id)")
    menuButton.identify(
      "automation-menu-\(row.id)", label: String(localized: "Actions for \(row.name)"))
    menuButton.isEnabled = !row.isBusy
    syncPlatformRow(row)
    contentView.display(warning, when: row.lastRunFailed)
    contentView.display(paused, when: row.isPaused)
    contentView.display(activity, when: row.isBusy)
    activity.isSpinning = row.isBusy
    requestLayout()
  }
  private var primaryAction: (@MainActor () -> Void)? {
    actions.open ?? (row?.isReadOnly == false ? actions.edit : nil)
  }
  @discardableResult
  private func invokePrimary() -> Bool {
    guard let primaryAction else { return false }
    primaryAction()
    return true
  }
  private func menuItems() -> [NativeMenuItem] {
    guard let row, !row.isBusy else { return [] }
    return actions.menuItems(for: row)
  }
  private func applyHover(_ hovered: Bool) {
    guard isHovered != hovered else { return }
    (isHovered, hoverOverlay.isHidden) = (hovered, !hovered)
    applyColors()
  }
  private func applyColors() {
    menuButton.setButtonTint(isHovered ? .primaryLabel : .secondaryLabel)
    let hoverTint = platformValue(
      mac: NativeColor.quaternaryFill.withAlphaComponent(0.05), ios: .quaternaryFill)
    hoverOverlay.setSurface(background: hoverTint, cornerRadius: AutomationStyle.cardRadius)
    effectView.setSurface(
      border: .separator, borderWidth: 0.5, cornerRadius: AutomationStyle.cardRadius)
    paused.setSurface(
      background: .quaternaryFill,
      cornerRadius: max(6, ceil(paused.intrinsicContentSize.height) / 2))
  }
  override func arrange(in rect: CGRect) {
    super.arrange(in: rect)
    let area = contentView.bounds
    hoverOverlay.place(in: area)
    let (target, gap, leading) = (Theme.Control.target, Theme.Spacing.small, Theme.Spacing.large)
    var trailing = max(0, area.width - gap - target)
    func place(
      _ view: NativeView, _ start: CGFloat, _ top: CGFloat, _ width: CGFloat, _ height: CGFloat
    ) {
      view.place(
        x: rightToLeft ? area.width - start - width : start, y: top, width: width, height: height)
    }
    place(menuButton, trailing, (area.height - target) / 2, target, target)
    placePrimaryTarget(width: trailing, height: area.height, using: place)
    if row?.isBusy == true {
      let size = activity.intrinsicContentSize
      trailing -= size.width + Theme.Spacing.medium
      place(activity, trailing, (area.height - size.height) / 2, size.width, size.height)
    }
    let available = max(0, trailing - Theme.Spacing.medium - leading)
    let (titleHeight, detailHeight) = (Self.titleFont.lineHeight, Self.detailFont.lineHeight)
    let titleTop = floor((area.height - titleHeight - Theme.Spacing.tiny - detailHeight) / 2)
    let badgeWidth = row?.isPaused == true ? paused.lineWidth + 12 : 0
    let warningWidth: CGFloat = row?.lastRunFailed == true ? 13 : 0
    let marks =
      (badgeWidth > 0 ? badgeWidth + gap : 0) + (warningWidth > 0 ? warningWidth + gap : 0)
    let labelInset: CGFloat = platformValue(mac: 2, ios: 0)
    let nameWidth = min(title.lineWidth, max(0, available - marks + labelInset))
    let textStart = leading - labelInset
    place(title, textStart, titleTop, nameWidth, titleHeight)
    var markX = textStart + nameWidth + gap
    if warningWidth > 0 {
      place(warning, markX, titleTop, warningWidth, titleHeight)
      markX += gap + warningWidth
    }
    if badgeWidth > 0 {
      let badgeH = ceil(paused.intrinsicContentSize.height)
      place(paused, markX, titleTop + floor((titleHeight - badgeH) / 2), badgeWidth, badgeH)
    }
    place(detail, textStart, titleTop + titleHeight + Theme.Spacing.tiny, available, detailHeight)
  }
  #if os(macOS)
    private func configurePlatform() {
      focusRingType = .exterior
      configureAccessibility(role: .group, isElement: true)
      menuButton.symbolConfiguration = .init(pointSize: 15, weight: .regular)
      menuButton.setAccessibilityRole(.popUpButton)
    }
    private func syncPrimaryAccess(row: AutomationRow) {}
    private func syncPlatformRow(_ row: AutomationRow) {
      detail.cell?.setAccessibilityIdentifier("automation-schedule-\(row.id)")
      paused.cell?.setAccessibilityIdentifier("automation-paused-\(row.id)")
      identify("automation-\(row.id)", label: row.name)
    }
    private func placePrimaryTarget(
      width: CGFloat, height: CGFloat,
      using place: (NativeView, CGFloat, CGFloat, CGFloat, CGFloat) -> Void
    ) {}
    override var acceptsFirstResponder: Bool { primaryAction != nil }
    override func accessibilityPerformPress() -> Bool { invokePrimary() }
    override var focusRingMaskBounds: NSRect { bounds }
    override func hitTest(_ point: NSPoint) -> NSView? {
      guard let hit = super.hitTest(point) else { return nil }
      return hit === menuButton || hit.isDescendant(of: menuButton) ? hit : self
    }
    override func mouseDown(with event: NSEvent) { if acceptsFirstResponder { focusKeyboard() } }
    override func mouseUp(with event: NSEvent) {
      guard event.clickCount == (actions.open == nil ? 2 : 1),
        bounds.contains(convert(event.locationInWindow, from: nil))
      else { return }
      _ = invokePrimary()
    }
    override func keyDown(with event: NSEvent) {
      if event.modifierFlags.isDisjoint(with: [.command, .control, .option]),
        [36, 49, 76].contains(event.keyCode), invokePrimary()
      {
        return
      }
      super.keyDown(with: event)
    }
    override func drawFocusRingMask() {
      NSBezierPath(
        roundedRect: bounds, xRadius: AutomationStyle.cardRadius,
        yRadius: AutomationStyle.cardRadius
      ).fill()
    }
  #else
    private let primaryButton = AutomationCardOpenButton(type: .custom)
    private lazy var editTap: UITapGestureRecognizer = {
      let tap = UITapGestureRecognizer(target: self, action: #selector(triggerEdit))
      (tap.numberOfTapsRequired, tap.cancelsTouchesInView) = (2, false)
      return tap
    }()
    private func configurePlatform() {
      primaryButton.addTarget(self, action: #selector(triggerOpen), for: .primaryActionTriggered)
      primaryButton.activate = { [weak self] in self?.invokePrimary() ?? false }
      primaryButton.addGestureRecognizer(editTap)
      primaryButton.isPointerInteractionEnabled = true
      menuButton.isPointerInteractionEnabled = true
      title.configureAccessibility(isElement: false)
      contentView.addSubview(primaryButton)
    }
    private func syncPrimaryAccess(row: AutomationRow) {
      let enabled = actions.open != nil || (!row.isReadOnly && actions.edit != nil)
      primaryButton.isEnabled = enabled
      primaryButton.accessibilityTraits = enabled ? .button : .staticText
      editTap.isEnabled = actions.open == nil && !row.isReadOnly && actions.edit != nil
    }
    private func syncPlatformRow(_ row: AutomationRow) {
      primaryButton.identify("automation-\(row.id)", label: row.name)
      var elements: [NativeView] = [primaryButton]
      if row.lastRunFailed { elements.append(warning) }
      if row.isPaused { elements.append(paused) }
      setAccessibleElements(elements + [detail, menuButton])
    }
    private func placePrimaryTarget(
      width: CGFloat, height: CGFloat,
      using place: (NativeView, CGFloat, CGFloat, CGFloat, CGFloat) -> Void
    ) { place(primaryButton, 0, 0, max(0, width), height) }
    @objc private func triggerOpen() { actions.open?() }
    @objc private func triggerEdit() {
      if actions.open == nil, row?.isReadOnly == false { actions.edit?() }
    }
  #endif
}
#if os(macOS)
  typealias MacAutomationCard = AutomationCardView
#else
  private final class AutomationCardOpenButton: UIButton {
    var activate: (() -> Bool)?
    override func accessibilityActivate() -> Bool { activate?() ?? false }
  }
#endif
