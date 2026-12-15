import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct WorkflowRunsSection {
  let runs: WorkflowSectionLoad<WorkflowRunRowState>
  let hasMore: Bool
  let isLoadingMore: Bool
  let actions: WorkflowDetailActions

  func makeView(in context: NativeViewContext) -> NativeView {
    let view = WorkflowRunSectionContent(frame: .zero)
    update(view, in: context)
    return view
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? WorkflowRunSectionContent)?.show(self, in: context)
  }
}

private final class WorkflowRunSectionContent: NativeSlot {
  private let rows = WorkflowRunRows(frame: .zero)
  private let list = NativeSlot(frame: .zero)
  private let more = NativeSlot(frame: .zero)

  func show(_ source: WorkflowRunsSection, in context: NativeViewContext) {
    if content == nil {
      let heading = contentLabel("Runs", font: context.font(.headline))
      #if os(macOS)
        heading.setAccessibilityRole(.init(rawValue: "AXHeading"))
      #else
        heading.accessibilityTraits.insert(.header)
      #endif
      content = NativeStack(spacing: Theme.Spacing.small, views: [heading, list, more])
    }
    more.content = nil
    switch source.runs {
    case .loading:
      list.content = AutomationLoadingRow(
        title: "Loading runs…", verticalPadding: Theme.Spacing.medium
      )
      .makeView(in: context)
    case .failed:
      list.content = contentLabel(
        "Couldn’t load runs.", font: context.font(.body), color: .secondaryText
      )
      .named("workflow-runs-error")
    case .loaded(let runs) where runs.isEmpty && !source.hasMore:
      list.content = contentLabel("No runs yet.", font: context.font(.body), color: .secondaryText)
        .named("workflow-runs-empty")
    case .loaded(let runs):
      rows.show(runs, actions: source.actions, nested: false, in: context)
      list.content = rows.named("workflow-runs")
      if source.hasMore, let load = source.actions.loadMoreRuns {
        let button = ContentAction(
          source.isLoadingMore ? "Loading…" : "Load more", in: context, action: load)
        button.isEnabled = context.isEnabled && !source.isLoadingMore
        more.content = button.named("workflow-runs-more")
      }
    }
    more.isHidden = more.content == nil
    invalidateMeasurement()
  }
}

/// Reuse visible controls by run id on a live status update or paged append.
private final class WorkflowRunRows: NativeSlot {
  private let list = NativeStack(spacing: Theme.Spacing.extraSmall)
  private var order: [String] = []
  private var rows: [String: WorkflowRunContent] = [:]

  func show(
    _ runs: [WorkflowRunRowState], actions: WorkflowDetailActions, nested: Bool,
    in context: NativeViewContext
  ) {
    let ids = runs.map(\.id)
    if !ids.starts(with: order) {
      list.reset()
      order.removeAll(keepingCapacity: true)
      let retained = Set(ids)
      rows = rows.filter { retained.contains($0.key) }
    }
    for (index, run) in runs.enumerated() {
      let row = rows[run.id] ?? WorkflowRunContent(frame: .zero)
      rows[run.id] = row
      row.show(run, actions: actions, nested: nested, in: context)
      if index >= order.count { list.append(row) }
    }
    order = ids
    content = list
  }
}

private final class WorkflowRunContent: NativeSlot {
  private let icon = NativeSlot(frame: .zero)
  private let title = contentLabel("", font: .systemFont(ofSize: 13), lines: 1)
  private let stamp = contentLabel("", font: .systemFont(ofSize: 11), color: .secondaryText)
  private let state = contentLabel("", font: .systemFont(ofSize: 11))
  private let starter = NativeSlot(frame: .zero)
  private let strip = NativeSlot(frame: .zero)
  private let nestedRuns = NativeSlot(frame: .zero)
  private let controls = NativeSlot(frame: .zero)
  private let archived = contentLabel(
    "Archived", font: .systemFont(ofSize: 11), color: .secondaryText)
  private lazy var link = PressableContent(title, label: "", in: .init()) {}
  private var since: Date?
  private var hoverColor = NativeColor.clear

  override init(frame: CGRect) {
    super.init(frame: frame)
    let summary = NativeStack(.horizontal, spacing: Theme.Spacing.small)
    summary.append(stamp)
    summary.append(state, share: 1)
    summary.append(archived)
    let column = NativeStack(
      spacing: Theme.Spacing.tiny, views: [link, summary, starter, strip, nestedRuns])
    let line = NativeStack(
      .horizontal, spacing: Theme.Spacing.medium,
      insets: .init(Theme.Spacing.small), alignment: .start)
    line.append(icon)
    line.append(column, share: 1)
    line.append(controls)
    content = line
    NotificationCenter.default.addObserver(
      self, selector: #selector(updateStamp), name: .NSCalendarDayChanged, object: nil)
    #if os(macOS)
      wantsLayer = true
      layer?.cornerRadius = Theme.Radius.medium
      addTrackingArea(
        NSTrackingArea(
          rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
          owner: self, userInfo: nil))
    #else
      layer.cornerRadius = Theme.Radius.medium
      addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hovered(_:))))
    #endif
  }

  #if os(macOS)
    override func mouseEntered(with event: NSEvent) { layer?.backgroundColor = hoverColor.cgColor }
    override func mouseExited(with event: NSEvent) { layer?.backgroundColor = nil }
  #else
    @objc private func hovered(_ gesture: UIHoverGestureRecognizer) {
      backgroundColor = gesture.state == .began || gesture.state == .changed ? hoverColor : .clear
    }
  #endif

  @objc private func updateStamp() {
    if let since {
      stamp.setContent(TaskTimes.stamp(since, now: .now))
      invalidateMeasurement()
    }
  }

  func show(
    _ run: WorkflowRunRowState, actions: WorkflowDetailActions, nested: Bool,
    in context: NativeViewContext
  ) {
    identify("workflow-run-\(run.id)")
    hoverColor = ThemeColor.hover.resolve(in: context)
    icon.content = TaskGlyph(state: run.glyph, number: 0).makeView(in: context)
    title.setContent(run.title)
    title.font = context.font(.body)
    link.button.invoke = { actions.openSession?(run.sessionID) }
    link.button.isEnabled = context.isEnabled
    link.button.identify("workflow-run-open-\(run.id)")
    link.button.explain("Open the session")
    link.button.describeContent(run.title)
    since = run.startedAt
    updateStamp()
    for field in [stamp, state, archived] { field.font = context.font(.caption1) }
    state.setContent(run.stateLabel)
    state.textColor = run.isWaiting ? Theme.brandAccent.resolve(in: context) : .secondaryText
    state.identify("workflow-run-state-\(run.id)")
    archived.isHidden = !run.isArchived
    starter.isHidden = run.startedBy == nil
    if let person = run.startedBy {
      let label = "Started by \(person.title)"
      let row = contentCaption(label, symbol: "arrow.turn.left.up", in: context)
      let action = PressableContent(row, label: label, in: context) {
        actions.openSession?(person.sessionID)
      }
      action.button.explain("Open the session that started this run")
      action.button.identify("workflow-run-started-by-\(run.id)")
      starter.content = action
    }
    strip.isHidden = run.steps.isEmpty
    if !run.steps.isEmpty {
      let progress = WorkflowRunStrip(run: run, actions: actions)
      if let view = strip.content {
        progress.update(view, in: context)
      } else {
        strip.content = progress.makeView(in: context)
      }
    }
    nestedRuns.isHidden = nested || run.descendants == nil
    if !nested, let descendants = run.descendants {
      let children = WorkflowDescendantsList(run: run, descendants: descendants, actions: actions)
      if let view = nestedRuns.content {
        children.update(view, in: context)
      } else {
        nestedRuns.content = children.makeView(in: context)
      }
    }
    controls.content = WorkflowRunControls(run: run, actions: actions).makeView(in: context)
  }
}

struct WorkflowDescendantsList {
  let run: WorkflowRunRowState
  let descendants: WorkflowDescendantsState
  let actions: WorkflowDetailActions

  func makeView(in context: NativeViewContext) -> NativeView {
    let view = WorkflowChildren(frame: .zero)
    update(view, in: context)
    return view
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? WorkflowChildren)?.show(self, in: context)
  }
}

private final class WorkflowChildren: NativeSlot {
  private var choice = DisclosureChoice.automatic
  private let rows = WorkflowRunRows(frame: .zero)
  private let more = NativeSlot(frame: .zero)
  private let toggle = ContentAction("", in: .init()) {}
  private let group = NativeStack(.horizontal, spacing: Theme.Spacing.medium, alignment: .fill)

  override init(frame: CGRect) {
    super.init(frame: frame)
    group.append(contentDivider(vertical: true), fixed: 2)
    group.append(NativeStack(spacing: Theme.Spacing.extraSmall, views: [rows, more]), share: 1)
    content = NativeStack(spacing: Theme.Spacing.extraSmall, views: [toggle, group])
  }

  func show(_ source: WorkflowDescendantsList, in context: NativeViewContext) {
    let runs = source.descendants
    let shown = choice.isOpen(byDefault: runs.startsOpen)
    let value = shown ? "Expanded" : "Collapsed"
    let icon = shown ? "chevron.down" : "chevron.forward"
    toggle.identify("workflow-run-descendants-\(source.run.id)")
    toggle.describeContent(runs.label)
    toggle.isEnabled = context.isEnabled
    #if os(macOS)
      toggle.alignment = context.isRightToLeft ? .right : .left
      toggle.title = runs.label
      toggle.font = context.font(.caption1)
      toggle.imagePosition = .imageLeading
      toggle.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
      toggle.contentTintColor = .secondaryLabelColor
      toggle.setAccessibilityValue(value)
    #else
      toggle.contentHorizontalAlignment = .leading
      toggle.configuration?.title = runs.label
      toggle.configuration?.image = UIImage(systemName: icon)
      toggle.accessibilityValue = value
      toggle.tintColor = .secondaryLabel
    #endif
    toggle.invoke = { [weak self] in
      self?.choice = shown ? .closed : .open
      self?.show(source, in: context)
    }
    group.isHidden = !shown
    if shown {
      rows.show(runs.rows, actions: source.actions, nested: true, in: context)
      if runs.hasMore, let load = source.actions.loadMoreDescendants {
        let button = ContentAction("Show more", in: context) { load(source.run.id) }
        button.isEnabled = context.isEnabled && !runs.isLoadingMore
        let line = NativeStack(.horizontal, spacing: Theme.Spacing.small)
        if runs.isLoadingMore { line.append(inspectorSpinner(compact: true)) }
        line.append(button.named("workflow-run-descendants-more-\(source.run.id)"))
        more.content = line
      } else {
        more.content = nil
      }
      more.isHidden = more.content == nil
    }
    invalidateMeasurement()
  }
}

/// Whether a list the user can fold is open: as the data says until the user chooses.
enum DisclosureChoice: Hashable, Sendable {
  /// It follows its default.
  case automatic
  /// The user opened it.
  case open
  /// The user closed it.
  case closed

  /// Whether it shows, given what it would do by itself.
  func isOpen(byDefault: Bool) -> Bool {
    switch self {
    case .automatic: byDefault
    case .open: true
    case .closed: false
    }
  }
}
