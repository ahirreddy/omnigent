import Foundation
import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Inspector panel displaying plan progress, task rows, history timelines, and workflow runs.
public struct TasksPanel {
  private let content: TasksPanelContent

  /// Creates the tasks panel.
  public init(content: TasksPanelContent) { self.content = content }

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
    (source, self.context) = (next, context)
    self.context.presentationAnchor = self
    if case .loaded(let list) = next.state {
      expanded.formIntersection(list.rows.map(\.id))
      let (request, changed) = (next.taskToShow, lastRequest != next.taskToShow)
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
      (jump, lastRequest) = (nil, nil)
      expanded.removeAll()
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
      return inspectorCentered(
        contentLabel(message, font: context.font(.callout), color: .secondaryText),
        ContentAction("Retry", in: context, action: source.retry).named("tasks-retry"))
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
        contents.append(
          ContentAction("Run a workflow", in: context) { [weak self] in
            self?.sheet = self?.context.presentSheet("Run a workflow", showsDone: false) { sheet in
              RunWorkflowSheet(source: workflow, close: sheet.dismiss).makeView(in: sheet)
            }
          }.named("tasks-run-workflow"))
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
    reuse({ InspectorTaskListView() }, { $0.update(tasks, environment: self.context) })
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
      done.setCancelKey()
      header.append(done)
      let stack = NativeStack(
        spacing: Theme.Spacing.medium, insets: .init(Theme.Spacing.large), views: [header])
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
    case .started(let startedAt, let text):
      Words(
        rest: TaskTimes.started(Date(timeIntervalSince1970: TimeInterval(startedAt)), now: date)
          + (text.map { " · \($0)" } ?? ""))
    }
  }
}

struct StepDescription {
  let text: String

  static func compactContext(_ context: NativeViewContext) -> NativeViewContext {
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
    NativeSlot(content: MarkdownView(text).makeView(in: Self.compactContext(context)))
      .named("tasks-step-description")
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    if let content = (view as? NativeSlot)?.content {
      MarkdownView(text).update(content, in: Self.compactContext(context))
    }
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
    let center = NativeStack(alignment: .center)
    center.appendSpace()
    center.append(
      contentLabel(
        text, font: .monospacedDigit(size: size, weight: .medium), color: tint, lines: 1))
    center.appendSpace()
    center.setSurface(border: tint, borderWidth: 1, cornerRadius: 9)
    return SizedContent(center, width: 18, height: 18)
  }
}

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

nonisolated enum TaskTimes {
  static let waitingForYou = "Waiting for you"

  static func ago(_ date: Date, now: Date) -> String {
    let short = RelativeTime.short(date, now: now)
    return short == "now" ? "just now" : "\(short) ago"
  }

  static func started(_ date: Date, now: Date) -> String {
    let short = RelativeTime.short(date, now: now)
    return short == "now" ? "Started just now" : "Started \(short) ago"
  }

  static func duration(_ seconds: TimeInterval) -> String {
    let whole = max(1, Int(seconds.rounded()))
    if whole < 60 { return "\(whole)s" }
    let (minutes, rest) = (whole / 60, whole % 60)
    if minutes < 60 { return rest > 0 ? "\(minutes)m \(rest)s" : "\(minutes)m" }
    let (hours, leftover) = (minutes / 60, minutes % 60)
    return leftover > 0 ? "\(hours)h \(leftover)m" : "\(hours)h"
  }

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

  static func names(_ names: [String]) -> String {
    guard let last = names.last else { return "" }
    return names.count == 1 ? last : "\(names.dropLast().joined(separator: ", ")) and \(last)"
  }
}

// MARK: - InspectorTaskList & Rows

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
    if let row = rows.task(id, offering: action) { content.perform(action, row) }
  }
}

struct InspectorTaskRows {
  nonisolated enum ID: Hashable, Sendable {
    case header
    case workflows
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
        let rich =
          row.goal.map {
            !$0.isEmpty && !TranscriptSecondaryProse.supports(MarkdownCache.shared.blocks(for: $0))
          } ?? false
        ids.append(rich ? .formattedHistory(row.id) : .history(row.id))
      }
    }
    if showsWorkflows { ids.append(.workflows) }
    (self.ids, self.tasks) = (ids, tasks)
  }
}

struct TaskListJump: Equatable {
  let id: String
  let token = UUID()
}

extension TaskRowState {
  var emphasized: Bool { [.running, .needsInput, .failed].contains(state) }
  var glyph: (symbol: String?, tint: ThemeColor) { state.glyph(number: Int(number)) }

  func tint(flashed: Bool) -> ThemeColor {
    if flashed { return ThemeColor.controlTint.opacity(0.14) }
    switch state {
    case .running: return ThemeColor.controlTint.opacity(0.06)
    case .needsInput: return ThemeColor.system(.systemPink).opacity(0.06)
    default: return .system(.clear)
    }
  }

  func timestamp(at date: Date) -> String? {
    endedDate.map { TaskTimes.stamp($0, now: date) }
      ?? runningSince.map { TaskTimes.duration(date.timeIntervalSince($0)) }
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
    (theme, scheme, contrast, typeSize, self.expanded, self.flashed) = (
      environment.omnigentTheme, environment.colorScheme, environment.colorSchemeContrast,
      environment.dynamicTypeSize, expanded, flashed
    )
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

// MARK: - InspectorTaskListView

final class InspectorTaskListView: NativeLayoutView {
  let list = NativeListView<Int, InspectorTaskRows.ID>(
    style: .plain, rowHeight: .automatic(estimated: platformValue(mac: 38, ios: 52)))
  private var source: InspectorTaskList?
  private var environment = NativeViewContext()

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(list)
    list.configureNonSelectable(separators: false)
    list.contentInsets = .init(bottom: Theme.Spacing.medium)
    list.tableView.configureAccessibility(label: "Tasks")
    list.reuseID = {
      switch $0 {
      case .header: "header"
      case .task: "task"
      case .history, .formattedHistory: "history"
      case .workflows: "slot"
      }
    }
    list.makeRow = {
      switch $0 {
      case "header": TaskHeaderCell()
      case "task": TaskRowCell()
      case "history": TaskHistoryCell()
      default: TaskSlotCell()
      }
    }
    list.configureRow = { [weak self] view, id, state in
      self?.configure(view, id: id, width: state.width)
    }
    list.onWidthChanged = { ($0 as? InspectorAutoRow)?.measure(width: $1) }
  }

  func update(_ next: InspectorTaskList, environment: NativeViewContext) {
    let previousJump = source?.jump
    (self.environment, source) = (environment, next)
    list.apply(rows: next.rows.ids)
    guard let jump = next.jump, jump != previousJump else { return }
    #if os(macOS)
      MainRunLoop.perform { [weak self] in
        MainActor.assumeIsolated {
          if let self, self.source?.jump == jump {
            self.list.reveal(.task(jump.id), position: .center)
          }
        }
      }
    #else
      list.reveal(.task(jump.id), position: .center)
    #endif
  }

  private func configure(_ view: NativeView, id: InspectorTaskRows.ID, width: CGFloat) {
    guard let source else { return }
    switch id {
    case .header:
      (view as? TaskHeaderCell)?.show(source, environment: environment, width: width)
    case .task(let key):
      guard let row = source.rows.tasks[key], let cell = view as? TaskRowCell else { return }
      cell.show(
        row, expanded: source.expanded.contains(key), flashed: source.jump?.id == key,
        hasMarker: source.hasMarker(key), environment: environment, width: width)
      cell.open = { [weak self] in self?.source?.showInChat($0) }
      cell.toggle = { [weak self] in self?.source?.toggle($0) }
      cell.perform = { [weak self] in self?.source?.perform($0, action: $1) }
    case .history(let key), .formattedHistory(let key):
      guard let row = source.rows.tasks[key] else { return }
      (view as? TaskHistoryCell)?.show(
        row, formatted: id == .formattedHistory(key), environment: environment, width: width)
    case .workflows:
      (view as? TaskSlotCell)?.show(source, in: environment, width: width)
    }
  }
}

final class TaskHistoryCell: InspectorAutoRow {
  let card = TaskHistoryCard(frame: .zero)
  override var defaultRowHeight: CGFloat { 1 }

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(card)
    card.heightChanged = { [weak self] width in
      self?.measure(width: width)
      self?.invalidateMeasurement()
    }
  }

  func show(_ row: TaskRowState, formatted: Bool, environment: NativeViewContext, width: CGFloat) {
    card.updateFormattedGoal(formatted ? row : nil, environment: environment)
    let changed = card.show(row, environment: environment)
    measure(width: width)
    if changed { invalidateMeasurement() }
  }

  override func rowHeight(for width: CGFloat) -> CGFloat { card.place(width: width) }
}

private final class TaskSlotCell: InspectorAutoRow {
  private let rows = NativeSlot(frame: .zero)
  private let stack: NativeStack
  private var runID: String?
  override var defaultRowHeight: CGFloat { 1 }

  override init(frame: CGRect) {
    rows.configureAccessibility(id: "tasks-descendant-runs", label: "Workflow runs")
    stack = NativeStack(
      spacing: Theme.Spacing.large, insets: .init(Theme.Spacing.medium),
      views: [contentDivider(), rows])
    super.init(frame: frame)
    addSubview(stack)
    stack.sizeDidChange = { [weak self] in
      guard let self else { return }
      self.measure(width: self.stack.frame.width)
      self.invalidateMeasurement()
    }
  }

  func show(_ source: InspectorTaskList, in context: NativeViewContext, width: CGFloat) {
    if let run = source.content.workflowRun, let descendants = run.descendants {
      let list = WorkflowDescendantsList(
        run: run, descendants: descendants, actions: source.content.workflowRunActions)
      let sameRun = run.id == runID
      runID = run.id
      rows.mountOrUpdate(
        keeping: sameRun, make: { list.makeView(in: context) },
        update: { list.update($0, in: context) })
    } else {
      rows.content = nil
    }
    measure(width: width)
  }

  override func rowHeight(for width: CGFloat) -> CGFloat {
    let height = ceil(stack.preferredSize(in: .init(width: width)).height)
    stack.place(x: 0, y: 0, width: width, height: height)
    return height
  }
}
