import Foundation
import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

private typealias TaskTable = InspectorTaskTable

/// The Tasks tab, as the web's `TasksPanel` shows it: the plan's name and where its tasks stand
/// over a strip of one segment per task, then a row per task with its state, its line, its time
/// and the menu its state offers. A plan's task opens its history; a task with a chat marker
/// scrolls the chat to it.
public struct TasksPanel {
  private let content: TasksPanelContent

  /// The tab.
  /// - Parameter content: What it shows and does.
  public init(content: TasksPanelContent) {
    self.content = content
  }

  /// Creates the task list and progress header.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let panel = TaskPanelContent(frame: .zero)
    update(panel, in: context)
    return panel
  }

  /// Applies the latest task states and actions to the panel.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? TaskPanelContent)?.show(content, in: context)
  }
}

extension NativeViewContext {
  /// How task markers link to the Tasks tab; `nil` leaves them plain text.
  public var taskMarkerLinks: TaskMarkerLinks? {
    get { self[TaskMarkerLinksOption.self] }
    set { self[TaskMarkerLinksOption.self] = newValue }
  }

  private enum TaskMarkerLinksOption: NativeContextKey {
    static let defaultValue: TaskMarkerLinks? = nil
  }
}

private final class TaskPanelContent: NativeSlot {
  private var source: TasksPanelContent?
  private var context = NativeViewContext()
  private var expanded: Set<String> = []
  private var jump: TaskListJump?
  private var clearFlash: Task<Void, Never>?
  private var loading: Task<Void, Never>?
  private var loadedAt: Date?
  private var lastRequest: String?
  private var sheet: NativeSheet?

  override init(frame: CGRect) {
    super.init(frame: frame)
    identify("tasks-panel")
    attachmentDidChange = { [weak self] attached in
      if attached { self?.loadRun() } else { self?.cancelLoad() }
    }
  }

  isolated deinit {
    loading?.cancel()
    clearFlash?.cancel()
  }

  func show(_ next: TasksPanelContent, in context: NativeViewContext) {
    source = next
    self.context = context
    self.context.presentationAnchor = self
    if case .loaded(let list) = next.state {
      expanded.formIntersection(list.rows.map(\.id))
      let request = next.taskToShow
      let changed = lastRequest != request
      lastRequest = request
      if let request, changed {
        flash(request)
        next.shown()
      } else {
        display(list, source: next)
      }
      loadRun()
    } else {
      cancelLoad()
      clearFlash?.cancel()
      jump = nil
      expanded.removeAll()
      lastRequest = nil
      content = status(next)
    }
  }

  private func status(_ source: TasksPanelContent) -> NativeView? {
    switch source.state {
    case .loading:
      let spinner = inspectorSpinner()
      spinner.describeContent("Loading tasks")
      return inspectorCentered(spinner)
    case .failed(let message):
      let label = contentLabel(message, font: context.font(.callout), color: .secondaryText)
      let retry = ContentAction("Retry", in: context, action: source.retry)
      return inspectorCentered(label, retry.named("tasks-retry"))
    case .empty:
      let message =
        source.runWorkflow == nil
        ? "Tasks show up here when the agent makes a to-do list."
        : "Tasks show up here when the agent makes a to-do list or you run a workflow."
      let contents = NativeStack(
        spacing: Theme.Spacing.small, alignment: .center,
        views: [
          contentIcon("checklist", size: 36),
          contentLabel("No tasks yet", font: context.font(.headline)),
          contentLabel(message, font: context.font(.body), color: .secondaryText),
        ])
      if let workflow = source.runWorkflow {
        let button = ContentAction("Run a workflow", in: context) { [weak self] in
          self?.sheet = self?.context.presentSheet("Run a workflow", showsDone: false) { sheet in
            RunWorkflowSheet(source: workflow, close: sheet.dismiss).makeView(in: sheet)
          }
        }
        contents.append(button.named("tasks-run-workflow"))
      }
      return inspectorCentered(contents).named("tasks-empty")
    case .loaded: return nil
    }
  }

  private func display(_ list: TaskListState, source: TasksPanelContent) {
    let rows = InspectorTaskRows(
      list.rows, expanded: expanded, showsWorkflows: source.workflowRun?.descendants != nil)
    let tasks = InspectorTaskList(
      list: list, content: source, rows: rows, jump: jump, expanded: expanded,
      select: { [weak self] in self?.flash($0) },
      toggle: { [weak self] id in
        guard let self else { return }
        if !self.expanded.insert(id).inserted { self.expanded.remove(id) }
        self.reload()
      },
      openGraph: { [weak self] in self?.openGraph() },
      saveWorkflow: { [weak self] in self?.saveWorkflow() })
    let table = TaskTable(source: tasks)
    if let current = content as? BoundControl<TaskTable> {
      current.apply(table, in: context)
    } else {
      content = table.makeView(in: context)
    }
  }

  private func reload() {
    if let source, case .loaded(let list) = source.state { display(list, source: source) }
  }

  private func flash(_ id: String) {
    jump = TaskListJump(id: id)
    reload()
    clearFlash?.cancel()
    clearFlash = Task { [weak self] in
      do { try await Task.sleep(for: Theme.Timing.pause(.milliseconds(1_400))) } catch { return }
      self?.jump = nil
      self?.reload()
    }
  }

  private func loadRun() {
    guard contentIsAttached, let source, case .loaded(let list) = source.state,
      let read = source.loadWorkflowRun
    else {
      cancelLoad()
      return
    }
    guard loading == nil || loadedAt != list.updatedDate else { return }
    cancelLoad()
    loadedAt = list.updatedDate
    loading = Task { await read() }
  }

  private func cancelLoad() {
    loading?.cancel()
    loading = nil
  }

  private func saveWorkflow() {
    guard let workflow = source?.saveAsWorkflow else { return }
    sheet = context.presentSheet("Save as workflow", showsDone: false) { sheet in
      SaveWorkflowSheet(source: workflow, close: sheet.dismiss).makeView(in: sheet)
    }
  }

  private func openGraph() {
    guard let graph = source?.graph, case .loaded(let list) = source?.state else { return }
    let title = list.planName ?? "Plan"
    sheet = context.presentSheet(
      title, size: CGSize(width: 720, height: 580), showsDone: false
    ) { sheet in
      let header = NativeStack(.horizontal, spacing: Theme.Spacing.medium)
      header.append(contentLabel(title, font: sheet.font(.headline)), share: 1)
      let done = ContentAction("Done", in: sheet, action: sheet.dismiss)
      #if os(macOS)
        done.keyEquivalent = "\u{1b}"
      #endif
      header.append(done)
      let stack = NativeStack(spacing: Theme.Spacing.medium, insets: .init(Theme.Spacing.large))
      stack.append(header)
      stack.append(WorkflowStepsGraph(graph: graph).makeView(in: sheet), share: 1)
      return stack.named("tasks-graph-sheet")
    }
  }
}

// MARK: - TasksPanelParts

extension TaskDetailLine {
  struct Words {
    var lead: String?
    var tint: ThemeColor?
    let rest: String
  }

  func words(at date: Date) -> Words {
    switch self {
    case .text(let text): Words(rest: text)
    case .cantStart(let failed): Words(lead: "Can't start", rest: " · \(failed) failed")
    case .ready(let goal):
      Words(lead: "Ready", tint: .controlTint, rest: goal.map { " · \($0)" } ?? "")
    case .waitingForYou(let text):
      Words(lead: TaskTimes.waitingForYou, tint: Theme.brandAccent, rest: " · \(text)")
    case .started(let at, let text):
      Words(
        rest: TaskTimes.started(Date(timeIntervalSince1970: TimeInterval(at)), now: date)
          + (text.map { " · \($0)" } ?? ""))
    }
  }
}

/// A workflow step's whole description as Markdown (web `StepDescription`): what it reads, does
/// and produces, then the details a run needs, at about the size of the history around it.
struct StepDescription {
  let text: String

  private func compact(_ context: NativeViewContext) -> NativeViewContext {
    var reading = context
    #if os(macOS)
      reading.typeRamp = TypeRamp(body: 11)
    #else
      let traits = UITraitCollection(preferredContentSizeCategory: context.dynamicTypeSize.category)
      let size = UIFontMetrics(forTextStyle: .body).scaledValue(for: 13, compatibleWith: traits)
      reading.typeRamp = TypeRamp(body: size, usesCompactLeading: context.hasDeviceHinge)
    #endif
    reading.markdownOutputRendering = .rich
    return reading
  }

  func makeView(in context: NativeViewContext) -> NativeLayoutView {
    let slot = NativeSlot(content: MarkdownView(text).makeView(in: compact(context)))
    return slot.named("tasks-step-description")
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    guard let content = (view as? NativeSlot)?.content else { return }
    MarkdownView(text).update(content, in: compact(context))
  }
}

struct TaskGlyph {
  let state: TaskState
  let number: Int

  func makeView(in context: NativeViewContext) -> NativeView {
    if state == .running { return inspectorSpinner(compact: true) }
    let style = state.glyph(number: number)
    let tint = style.tint.resolve(in: context)
    if let symbol = style.symbol { return contentIcon(symbol, size: 18, color: tint) }
    let text = String(number)
    let size = max(5, min(10, 21 / CGFloat(text.count)))
    let label = contentLabel(
      text,
      font: .monospacedDigitSystemFont(ofSize: size, weight: .medium), color: tint, lines: 1)
    let center = NativeStack(alignment: .center)
    center.appendSpace()
    center.append(label)
    center.appendSpace()
    #if os(macOS)
      center.wantsLayer = true
      center.layer?.cornerRadius = 9
      center.layer?.borderWidth = 1
      center.layer?.borderColor = tint.cgColor
    #else
      center.layer.cornerRadius = 9
      center.layer.borderWidth = 1
      center.layer.borderColor = tint.cgColor
    #endif
    return SizedContent(center, width: 18, height: 18)
  }
}

/// The tab's colors and symbols, by state, as the web's `SEGMENT_COLORS` sets them; running and
/// ready take the window's accent.
nonisolated enum TaskStyle {
  static func segment(_ state: TaskState) -> ThemeColor {
    switch state {
    case .waiting: .primary.opacity(0.1)
    case .ready: ThemeColor.controlTint.opacity(0.25)
    case .running: .controlTint
    case .stopped: .system(.systemGray)
    case .needsInput: .system(.systemPink)
    case .done: .system(.systemGreen)
    case .failed: .system(.systemRed)
    }
  }

  static func tint(_ state: TaskState) -> ThemeColor {
    switch state {
    case .needsInput: .system(.systemPink)
    case .running, .ready: .controlTint
    case .failed: .system(.systemRed)
    default: .secondary
    }
  }

  static func symbol(_ action: TaskMenuAction) -> String {
    switch action {
    case .stop: "stop.fill"
    case .retry: "arrow.counterclockwise"
    case .run, .`continue`, .proceed: "play.fill"
    }
  }
}

/// How the tab writes times, as the web's `relativeTime`, `formatDuration` and
/// `formatMessageTimestamp` do.
nonisolated enum TaskTimes {
  /// What a task waiting for the user says.
  static let waitingForYou = "Waiting for you"

  /// "just now", "3m ago".
  static func ago(_ date: Date, now: Date) -> String {
    let short = RelativeTime.short(date, now: now)
    return short == "now" ? "just now" : "\(short) ago"
  }

  /// "Started just now", "Started 3m ago".
  static func started(_ date: Date, now: Date) -> String {
    let short = RelativeTime.short(date, now: now)
    return short == "now" ? "Started just now" : "Started \(short) ago"
  }

  /// "8s", "1m 46s", "1h 2m".
  static func duration(_ seconds: TimeInterval) -> String {
    let whole = max(1, Int(seconds.rounded()))
    if whole < 60 { return "\(whole)s" }
    let minutes = whole / 60
    let rest = whole % 60
    if minutes < 60 { return rest > 0 ? "\(minutes)m \(rest)s" : "\(minutes)m" }
    let hours = minutes / 60
    let leftover = minutes % 60
    return leftover > 0 ? "\(hours)h \(leftover)m" : "\(hours)h"
  }

  /// "8:56 PM" today, "Nov 11, 8:56 PM" earlier this year, else with the year.
  static func stamp(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
    let time = date.formatted(date: .omitted, time: .shortened)
    if calendar.isDate(date, inSameDayAs: now) { return time }
    let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
    let day =
      sameYear
      ? date.formatted(.dateTime.month(.abbreviated).day())
      : date.formatted(.dateTime.month(.abbreviated).day().year())
    return "\(day), \(time)"
  }

  /// "A", "A and B", "A, B and C".
  static func names(_ names: [String]) -> String {
    guard let last = names.last else { return "" }
    return names.count == 1 ? last : "\(names.dropLast().joined(separator: ", ")) and \(last)"
  }
}

// MARK: - InspectorTaskList

struct InspectorTaskList {
  let list: TaskListState
  let content: TasksPanelContent
  let rows: InspectorTaskRows
  let jump: TaskListJump?
  let expanded: Set<String>
  let select: (String) -> Void
  let toggle: (String) -> Void
  var openGraph: () -> Void = {}
  var saveWorkflow: () -> Void = {}

  func showInChat(_ id: String) {
    if let row = rows.tasks[id], let marker = content.markerRowID(for: row) {
      content.showInChat(marker)
    }
  }

  func hasMarker(_ id: String) -> Bool {
    rows.tasks[id].flatMap { content.markerRowID(for: $0) } != nil
  }

  func perform(_ id: String, action: TaskMenuAction) {
    guard let row = rows.task(id, offering: action) else { return }
    content.perform(action, row)
  }
}

/// Both task tables embed the same expandable list of workflow runs.
final class WorkflowTaskSlot: NativeSlot {
  private let body = NativeStack(spacing: Theme.Spacing.large, insets: .init(Theme.Spacing.medium))
  private let rows = NativeSlot(frame: .zero)
  private var runID: String?

  override init(frame: CGRect) {
    super.init(frame: frame)
    body.append(contentDivider())
    body.append(rows)
    rows.identify("tasks-descendant-runs")
    rows.describeContent("Workflow runs")
    content = body
  }

  func show(_ source: InspectorTaskList, in context: NativeViewContext) {
    guard let run = source.content.workflowRun, let descendants = run.descendants else {
      rows.content = nil
      return
    }
    let list = WorkflowDescendantsList(
      run: run, descendants: descendants, actions: source.content.workflowRunActions)
    if let view = rows.content, run.id == runID {
      list.update(view, in: context)
    } else {
      runID = run.id
      rows.content = list.makeView(in: context)
    }
  }
}

// MARK: - InspectorTaskRows

struct InspectorTaskRows {
  nonisolated enum ID: Hashable, Sendable {
    case header, workflows
    case task(String)
    case history(String)
    case formattedHistory(String)
  }

  let ids: [ID]
  let tasks: [String: TaskRowState]

  func task(_ id: String, offering action: TaskMenuAction) -> TaskRowState? {
    guard let row = tasks[id], row.menuItem?.kind == action else { return nil }
    return row
  }

  init(_ rows: [TaskRowState], expanded: Set<String>, showsWorkflows: Bool) {
    var ids: [ID] = [.header]
    var tasks: [String: TaskRowState] = [:]
    for row in rows where tasks[row.id] == nil {
      tasks[row.id] = row
      ids.append(.task(row.id))
      if !row.isNative && expanded.contains(row.id) {
        if let goal = row.goal, !goal.isEmpty,
          !TranscriptSecondaryProse.supports(MarkdownCache.shared.blocks(for: goal))
        {
          ids.append(.formattedHistory(row.id))
        } else {
          ids.append(.history(row.id))
        }
      }
    }
    if showsWorkflows { ids.append(.workflows) }
    self.ids = ids
    self.tasks = tasks
  }
}

struct TaskListJump: Equatable {
  let id: String
  let token = UUID()
}

extension TaskRowState {
  var emphasized: Bool { [.running, .needsInput, .failed].contains(state) }

  func tint(flashed: Bool) -> ThemeColor {
    if flashed { return ThemeColor.controlTint.opacity(0.14) }
    switch state {
    case .running: return ThemeColor.controlTint.opacity(0.06)
    case .needsInput: return ThemeColor.system(.systemPink).opacity(0.06)
    default: return .system(.clear)
    }
  }

  var glyph: (symbol: String?, tint: ThemeColor) { state.glyph(number: Int(number)) }

  func timestamp(at date: Date) -> String? {
    if let endedDate { return TaskTimes.stamp(endedDate, now: date) }
    if let runningSince { return TaskTimes.duration(date.timeIntervalSince(runningSince)) }
    return nil
  }
}

struct InspectorTaskAppearance: Equatable {
  let theme: OmnigentTheme
  let scheme: InterfaceScheme
  let contrast: InterfaceContrast
  let typeSize: InterfaceTextSize
  let expanded: Bool
  let flashed: Bool

  init(_ environment: NativeViewContext, expanded: Bool, flashed: Bool) {
    theme = environment.omnigentTheme
    scheme = environment.colorScheme
    contrast = environment.colorSchemeContrast
    typeSize = environment.dynamicTypeSize
    self.expanded = expanded
    self.flashed = flashed
  }
}

extension TaskHistoryLine {
  var detailSuffix: String { text.map { " · \($0)" } ?? "" }
  var timeText: String { date.formatted(date: .omitted, time: .shortened) }
}

extension TaskState {
  func glyph(number: Int) -> (symbol: String?, tint: ThemeColor) {
    switch self {
    case .running: (nil, .controlTint)
    case .needsInput: ("questionmark.bubble.fill", Theme.brandAccent)
    case .done: ("checkmark.circle.fill", Theme.success)
    case .failed: ("xmark.circle.fill", Theme.failure)
    case .stopped: ("circle.dashed", Theme.secondary)
    case .ready, .waiting:
      (
        (0...50).contains(number) ? "\(number).circle" : nil,
        self == .ready ? .controlTint : Theme.secondary
      )
    }
  }
}

// MARK: - MacInspectorTaskList

/// Cross-platform Tasks list backed by ``NativeListView``.
struct InspectorTaskTable: NativeControlConfiguration {
  typealias Coordinator = Void
  typealias Control = InspectorTaskListView
  let source: InspectorTaskList

  func makeControl(context: Context) -> InspectorTaskListView { InspectorTaskListView() }

  static func releaseControl(_ view: InspectorTaskListView, coordinator: ()) {
    view.stopClock()
  }

  func refresh(_ view: InspectorTaskListView, context: Context) {
    view.update(source, environment: context.environment)
  }
}

final class InspectorTaskListView: NativeLayoutView {
  let list: NativeListView<Int, InspectorTaskRows.ID>
  private var source: InspectorTaskList?
  private var environment = NativeViewContext()
  #if os(iOS)
    private var timer: Timer?
    private var interval: TimeInterval?
  #endif

  override init(frame: CGRect) {
    #if os(macOS)
      list = NativeListView(style: .plain, rowHeight: .automatic(estimated: 38))
    #else
      list = NativeListView(style: .plain, rowHeight: .automatic(estimated: 52))
    #endif
    super.init(frame: frame)
    addSubview(list)
    configureList()
  }

  isolated deinit { stopClock() }

  private func configureList() {
    list.selectionMode = .none
    list.highlightStyle = .none
    list.showsSeparators = false
    list.contentInsets = .init(bottom: Theme.Spacing.medium)
    list.reuseID = { id in
      switch id {
      case .header: "header"
      case .task: "task"
      case .history, .formattedHistory: "history"
      case .workflows: "slot"
      }
    }
    #if os(macOS)
      list.tableView.setAccessibilityLabel("Tasks")
      list.makeRow = { key in
        switch key {
        case "header": MacTaskHeaderCell()
        case "task": MacInspectorTaskCell()
        case "history": MacTaskHistoryCell()
        default: MacTaskSlotCell()
        }
      }
      list.configureRow = { [weak self] view, id, state in
        self?.configureMac(view, id: id, width: state.width)
      }
      list.onWidthChanged = { view, width in
        if let cell = view as? MacTaskHeaderCell {
          cell.measure(width: width)
        } else if let cell = view as? MacInspectorTaskCell {
          cell.measure(width: width)
        } else if let cell = view as? MacTaskHistoryCell {
          cell.measure(width: width)
        } else if let cell = view as? MacTaskSlotCell {
          cell.measure(width: width)
        }
      }
    #else
      list.tableView.accessibilityLabel = "Tasks"
      list.makeUIKitCell = { _, key in
        switch key {
        case "header": MobileTaskHeaderCell(style: .default, reuseIdentifier: key)
        case "task": MobileInspectorTaskCell(style: .default, reuseIdentifier: key)
        case "history": MobileTaskHistoryCell(style: .default, reuseIdentifier: key)
        default: MobileInspectorContentCell(style: .default, reuseIdentifier: key)
        }
      }
      list.configureUIKitCell = { [weak self] cell, id, _ in
        self?.configureTouch(cell, id: id)
      }
      list.onRowDisplayed = { [weak self] _ in self?.updateClock() }
      attachmentDidChange = { [weak self] attached in
        if attached { self?.updateClock() } else { self?.stopClock() }
      }
    #endif
  }

  func update(_ next: InspectorTaskList, environment: NativeViewContext) {
    let previousJump = source?.jump
    self.environment = environment
    source = next
    list.apply(rows: next.rows.ids)
    if let jump = next.jump, jump != previousJump {
      #if os(macOS)
        MainRunLoop.perform { [weak self] in
          MainActor.assumeIsolated {
            guard let self, self.source?.jump == jump else { return }
            self.list.reveal(.task(jump.id), position: .center)
          }
        }
      #else
        list.reveal(.task(jump.id), position: .center)
      #endif
    }
    #if os(iOS)
      updateClock()
    #endif
  }

  func stopClock() {
    #if os(iOS)
      setInterval(nil)
    #endif
  }

  #if os(macOS)
    private func configureMac(_ cell: NSView, id: InspectorTaskRows.ID, width: CGFloat) {
      guard let source else { return }
      if let cell = cell as? MacTaskHeaderCell {
        cell.show(source, environment: environment, width: width)
      } else if case .task(let key) = id, let row = source.rows.tasks[key],
        let cell = cell as? MacInspectorTaskCell
      {
        cell.show(
          row, expanded: source.expanded.contains(key), flashed: source.jump?.id == key,
          hasMarker: source.hasMarker(key), environment: environment, width: width)
        cell.open = { [weak self] in self?.source?.showInChat($0) }
        cell.toggle = { [weak self] in self?.source?.toggle($0) }
        cell.perform = { [weak self] in self?.source?.perform($0, action: $1) }
      } else if let cell = cell as? MacTaskHistoryCell {
        switch id {
        case .history(let key), .formattedHistory(let key):
          guard let row = source.rows.tasks[key] else { return }
          cell.show(
            row, formatted: id == .formattedHistory(key), environment: environment, width: width)
        default: return
        }
      } else if let cell = cell as? MacTaskSlotCell {
        cell.show(source, in: environment, width: width)
      }
    }
  #else
    private func configureTouch(_ cell: UITableViewCell, id: InspectorTaskRows.ID) {
      guard let source else { return }
      switch id {
      case .header:
        (cell as? MobileTaskHeaderCell)?.show(source, environment: environment)
      case .task(let key):
        guard let row = source.rows.tasks[key], let cell = cell as? MobileInspectorTaskCell else {
          return
        }
        cell.toggle = { [weak self] in self?.source?.toggle($0) }
        cell.perform = { [weak self] in self?.source?.perform($0, action: $1) }
        cell.open = { [weak self] in self?.source?.showInChat($0) }
        cell.show(
          row, expanded: source.expanded.contains(key), flashed: source.jump?.id == key,
          hasMarker: source.hasMarker(key), in: environment)
      case .history(let key), .formattedHistory(let key):
        guard let row = source.rows.tasks[key], let cell = cell as? MobileTaskHistoryCell else {
          return
        }
        cell.show(row, formatted: id == .formattedHistory(key), environment: environment)
      case .workflows:
        guard let cell = cell as? MobileInspectorContentCell else { return }
        let content = cell.content as? WorkflowTaskSlot ?? WorkflowTaskSlot(frame: .zero)
        cell.show(content)
        content.show(source, in: environment)
      }
    }

    private func updateClock() {
      guard window != nil else {
        setInterval(nil)
        return
      }
      let next = list.tableView.visibleCells
        .compactMap { ($0 as? MobileInspectorTaskCell)?.interval }.min()
      setInterval(next)
    }

    private func setInterval(_ next: TimeInterval?) {
      guard interval != next else { return }
      interval = next
      timer?.invalidate()
      timer = nil
      guard let next else { return }
      let timer = Timer(timeInterval: next, repeats: true) { [weak self] _ in
        MainActor.assumeIsolated {
          guard let self else { return }
          let now = Date.now
          for case let cell as MobileInspectorTaskCell in self.list.tableView.visibleCells
          where cell.interval != nil { cell.tick(now) }
        }
      }
      timer.tolerance = next * 0.1
      RunLoop.main.add(timer, forMode: .common)
      self.timer = timer
    }
  #endif
}

#if os(macOS)
  final class MacTaskHistoryCell: NSTableCellView {
    let card = TaskHistoryCard(frame: .zero)
    private lazy var measuredHeight = heightAnchor.constraint(equalToConstant: 1)
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
      super.init(frame: frame)
      addSubview(card)
      card.heightChanged = { [weak self] width in self?.measure(width: width) }
      measuredHeight.isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ row: TaskRowState, formatted: Bool, environment: NativeViewContext, width: CGFloat)
    {
      card.updateFormattedGoal(formatted ? row : nil, environment: environment)
      card.show(row, environment: environment)
      measure(width: width)
    }

    func measure(width: CGFloat) {
      guard width > 1 else { return }
      let height = card.place(width: width)
      if height != measuredHeight.constant { measuredHeight.constant = height }
    }
  }

  private final class MacTaskSlotCell: NSTableCellView {
    private let content = WorkflowTaskSlot(frame: .zero)
    private lazy var measuredHeight = heightAnchor.constraint(equalToConstant: 1)
    override var isFlipped: Bool { true }

    func show(_ source: InspectorTaskList, in context: NativeViewContext, width: CGFloat) {
      content.show(source, in: context)
      measure(width: width)
    }

    func measure(width: CGFloat) {
      guard width > 1 else { return }
      let height = ceil(content.preferredSize(in: .init(width: width)).height)
      content.place(in: CGRect(x: 0, y: 0, width: width, height: height))
      if height != measuredHeight.constant { measuredHeight.constant = height }
    }

    override init(frame: NSRect) {
      super.init(frame: frame)
      addSubview(content)
      content.sizeDidChange = { [weak self] in
        guard let self else { return }
        self.measure(width: self.content.frame.width)
      }
      measuredHeight.isActive = true
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
  }
#else
  final class MobileTaskHistoryCell: UITableViewCell {
    let card = TaskHistoryCard(frame: .zero)

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      selectionStyle = .none
      backgroundColor = .clear
      contentView.addSubview(card)
      card.heightChanged = { [weak self] _ in self?.invalidateHeight() }
    }

    func show(_ row: TaskRowState, formatted: Bool, environment: NativeViewContext) {
      card.updateFormattedGoal(formatted ? row : nil, environment: environment)
      if card.show(row, environment: environment) { invalidateHeight() }
    }

    private func invalidateHeight() {
      setNeedsLayout()
      contentView.invalidateIntrinsicContentSize()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func systemLayoutSizeFitting(
      _ targetSize: CGSize,
      withHorizontalFittingPriority horizontalFittingPriority: UILayoutPriority,
      verticalFittingPriority: UILayoutPriority
    ) -> CGSize {
      CGSize(width: targetSize.width, height: card.place(width: targetSize.width))
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      card.place(width: contentView.bounds.width)
    }
  }
#endif
