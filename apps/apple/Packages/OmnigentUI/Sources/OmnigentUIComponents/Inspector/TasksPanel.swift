import CoreGraphics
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
  private var (clearFlash, loading): (Task<Void, Never>?, Task<Void, Never>?) = (nil, nil)
  private var (loadedAt, lastRequest, sheet): (Date?, String?, NativeSheet?) = (nil, nil, nil)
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
      }, openGraph: { [weak self] in self?.openGraph() },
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
      let done = ContentAction("Done", in: sheet, action: sheet.dismiss)
      done.setCancelKey()
      let header = NativeStack.spread(
        contentLabel(title, font: sheet.font(.headline)), [done], spacing: Theme.Spacing.medium)
      let stack = NativeStack(
        spacing: Theme.Spacing.medium, insets: .init(Theme.Spacing.large), views: [header])
      stack.append(WorkflowStepsGraph(graph: graph).makeView(in: sheet), share: 1)
      return stack.named("tasks-graph-sheet")
    }
  }
}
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
    let center = NativeStack(alignment: .center)
    center.appendSpace()
    center.append(
      contentLabel(
        text,
        font: .monospacedDigit(size: max(5, min(10, 21 / CGFloat(text.count))), weight: .medium),
        color: tint, lines: 1))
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
  var header: TaskHeaderPresentation { TaskHeaderPresentation(self) }
  var progress: TaskProgressStrip {
    TaskProgressStrip(
      segments: list.rows.map(TaskProgressSegment.init), prefix: "tasks-segment", open: select)
  }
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
  func performRun(_ action: TaskHeaderPresentation.Run) {
    guard header.run == action else { return }
    if action == .stop { content.stop() } else if action == .resume { content.continuePlan() }
  }
}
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
    (theme, scheme, contrast) = (
      environment.omnigentTheme, environment.colorScheme, environment.colorSchemeContrast
    )
    (typeSize, self.expanded, self.flashed) = (environment.dynamicTypeSize, expanded, flashed)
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
struct TaskHeaderPresentation: Equatable {
  enum Run: Equatable {
    case none, stop, stopping, resume
  }
  let planName: String?
  let updatedAt: Date?
  let run: Run
  let showsGraph: Bool
  let showsSave: Bool
  let saveDisabledReason: String?
  private let title: String
  private let counts: [TaskCountLine]
  private let paused: String?
  init(_ source: InspectorTaskList) {
    let list = source.list
    (planName, updatedAt, title, counts, paused) = (
      list.planName, list.updatedDate, list.summary, list.counts, list.paused
    )
    let controls = planName != nil || updatedAt != nil
    showsGraph = controls && source.content.graph != nil
    showsSave = controls && source.content.saveAsWorkflow != nil
    saveDisabledReason = source.content.saveAsWorkflow?.disabledReason
    run =
      !controls
      ? .none
      : (list.isStopping
        ? .stopping : (list.canStop ? .stop : (list.canContinue ? .resume : .none)))
  }
  func summary(in environment: NativeViewContext) -> NSAttributedString {
    let regular = environment.font(.callout)
    let medium = environment.font(.callout, weight: .medium)
    func part(_ text: String, _ tint: ThemeColor, font: PlatformFont) -> NSAttributedString {
      NSAttributedString(
        string: text, attributes: [.font: font, .foregroundColor: tint.resolve(in: environment)])
    }
    let result = NSMutableAttributedString(attributedString: part(title, .primary, font: medium))
    let separator = part(" · ", Theme.secondary, font: regular)
    for count in counts {
      result.append(separator)
      result.append(part(count.text, TaskStyle.tint(count.state), font: medium))
    }
    if let paused {
      result.append(separator)
      result.append(part(paused, Theme.secondary, font: regular))
    }
    return result
  }
}
final class TaskHeaderClock {
  var changed: (String?) -> Void = { _ in }
  private var (timer, date, label): (Timer?, Date?, String?) = (nil, nil, nil)
  isolated deinit { timer?.invalidate() }
  func update(_ updatedAt: Date?, visible: Bool) {
    let scheduled = visible && updatedAt != nil
    guard updatedAt != date || scheduled != (timer != nil) else { return }
    date = updatedAt
    refresh()
    if !scheduled {
      timer?.invalidate()
      timer = nil
    } else if timer == nil {
      timer = makeMainTimer(interval: 30) { [weak self] in self?.refresh() }
    }
  }
  private func refresh() {
    let next = date.map { String(localized: "Updated \(TaskTimes.ago($0, now: .now))") }
    guard label != next else { return }
    label = next
    changed(next)
  }
}
private final class InspectorTaskListView: NativeLayoutView {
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
private final class TaskHistoryCell: InspectorAutoRow {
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
  private let rows = NativeSlot()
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
private final class TaskHistoryCard: NativeLayoutView {
  private let events = TaskHistoryDocument()
  private let (dependencies, empty) = (NativeLabel(), NativeLabel())
  private let environment = TranscriptTableEnvironment()
  private var palette: MessageTextPalette?
  private lazy var prose = TranscriptSecondaryProse(environment: environment) { [weak self] in
    self?.palette
  }
  private struct Display: Equatable {
    let task: TaskRowState
    let style: InspectorTaskAppearance
    let context: NativeFont
    let locale: Locale
    let direction: InterfaceDirection
    let scale: CGFloat
    let code: MessageCodeFont
  }
  private var (display, lastWidth, goal): (Display?, CGFloat?, String?) = (nil, nil, nil)
  private var rtl = false
  private var formattedGoal: NativeLayoutView?
  var heightChanged: ((CGFloat) -> Void)?
  override init(frame: CGRect) {
    super.init(frame: frame)
    configureSemanticGroup()
    addSubviews([dependencies, empty, events])
  }
  func updateFormattedGoal(_ row: TaskRowState?, environment: NativeViewContext) {
    guard let row, let text = row.goal else {
      if formattedGoal != nil { display = nil }
      formattedGoal?.removeFromSuperview()
      formattedGoal = nil
      return
    }
    let description = StepDescription(text: text)
    if let formattedGoal, display?.task.id == row.id {
      description.update(formattedGoal, in: environment)
    } else {
      display = nil
      formattedGoal?.removeFromSuperview()
      let content = description.makeView(in: environment)
      content.sizeDidChange = { [weak self] in self?.goalResized() }
      formattedGoal = content
      addSubview(content)
    }
  }
  private func goalResized() {
    guard let width = lastWidth, formattedGoal != nil else { return }
    lastWidth = nil
    heightChanged?(width)
  }
  @discardableResult
  func show(_ row: TaskRowState, environment values: NativeViewContext) -> Bool {
    environment.values = values
    let next = Display(
      task: row, style: InspectorTaskAppearance(values, expanded: true, flashed: false),
      context: values.font(.caption1), locale: values.locale, direction: values.layoutDirection,
      scale: values.displayScale, code: MessageCodeFont())
    guard display != next else { return false }
    (display, lastWidth, rtl) = (next, nil, values.layoutDirection == .rightToLeft)
    goal = formattedGoal == nil ? row.goal.flatMap { $0.isEmpty ? nil : $0 } : nil
    events.show(row.history, environment: values)
    events.isHidden = row.history.isEmpty
    empty.isHidden = !row.history.isEmpty
    dependencies.isHidden = row.dependsOn.isEmpty
    configureAccessibility(label: String(localized: "\(row.name) history"))
    setSurface(
      background: ThemeColor.primary.resolve(in: values).withAlphaComponent(0.055),
      cornerRadius: Theme.Radius.small)
    if !dependencies.isHidden {
      let names = TaskTimes.names(row.dependsOn)
      set(dependencies, text: String(localized: "After \(names)"), emphasized: names, in: values)
    }
    if !empty.isHidden {
      set(empty, text: String(localized: "Nothing recorded yet."), in: values)
    }
    if goal != nil {
      let style = MessageTextStyle(
        environment: StepDescription.compactContext(values), code: next.code)
      if palette?.style != style { palette = MessageTextPalette(style) }
    } else {
      prose.close()
    }
    return true
  }
  private func set(
    _ label: NativeLabel, text: String, emphasized: String? = nil, in values: NativeViewContext
  ) {
    let value = NSMutableAttributedString(
      string: text,
      attributes: [
        .font: values.font(.caption1), .foregroundColor: Theme.secondary.resolve(in: values),
      ])
    if let emphasized, let range = text.range(of: emphasized, options: .backwards) {
      value.addAttribute(
        .foregroundColor, value: ThemeColor.primary.resolve(in: values),
        range: NSRange(range, in: text))
    }
    if label.attributedText != value { label.attributedText = value }
    label.align(rtl ? .right : .left)
  }
  @discardableResult
  func place(width: CGFloat) -> CGFloat {
    let (inset, gap) = (Theme.Spacing.medium, Theme.Spacing.small)
    guard width != lastWidth else { return frame.height + gap }
    lastWidth = width
    let indent = min(30, max(0, width - 4 * inset - 40))
    let available = max(1, width - 4 * inset - indent)
    var top = inset
    func position(_ label: NativeLabel) {
      let height = label.height(for: available)
      label.place(x: inset, y: top, width: available, height: height)
      top += height
    }
    if !dependencies.isHidden {
      position(dependencies)
      top += gap
    }
    if let formattedGoal {
      let height = ceil(formattedGoal.preferredSize(in: .init(width: available)).height)
      formattedGoal.place(x: inset, y: top, width: available, height: height)
      top += height + gap
    }
    if let goal,
      let height = prose.show(
        goal, streaming: false, in: self, at: CGPoint(x: inset, y: top), width: available)
    {
      top += height + gap
    }
    if events.isHidden {
      position(empty)
    } else {
      let height = events.layoutLines(width: available).height
      events.place(x: inset, y: top, width: available, height: height)
      top += height
    }
    prose.textView?.identify("tasks-step-description")
    let candidates: [NativeView?] = [dependencies, formattedGoal ?? prose.textView, empty, events]
    setAccessibleElements(candidates.compactMap(\.self).filter { !$0.isHidden })
    place(x: rtl ? inset : inset + indent, y: 0, width: available + 2 * inset, height: top + inset)
    return frame.height + gap
  }
}
final class TaskHistoryEventLayout {
  struct Geometry {
    var frames: [CGRect]
    var height: CGFloat
    func firstVisible(at offset: CGFloat) -> Int {
      var (lower, upper) = (0, frames.count)
      while lower < upper {
        let middle = lower + (upper - lower) / 2
        if frames[middle].maxY <= offset { lower = middle + 1 } else { upper = middle }
      }
      return lower
    }
  }
  struct Columns {
    let dot: CGRect
    let label: CGRect
    let time: CGRect
  }
  final class Line {
    let entry: TaskHistoryLine
    let text: NSAttributedString
    let time: NSAttributedString
    let timeWidth: CGFloat
    let tint: PlatformColor
    private var heights = BoundedCache<CGFloat, CGFloat>(limit: 3)
    init(_ entry: TaskHistoryLine, layout: TaskHistoryEventLayout, environment: NativeViewContext) {
      self.entry = entry
      let label = NSMutableAttributedString(
        string: entry.label, attributes: [.font: layout.font, .foregroundColor: layout.primary])
      label.append(
        NSAttributedString(
          string: entry.detailSuffix,
          attributes: [.font: layout.font, .foregroundColor: layout.secondary]))
      text = label
      time = NSAttributedString(
        string: entry.timeText,
        attributes: [.font: layout.timeFont, .foregroundColor: layout.secondary])
      timeWidth = ceil(time.size().width)
      tint = TaskStyle.segment(entry.state).resolve(in: environment)
    }
    func messageHeight(width: CGFloat) -> CGFloat {
      heights.value(for: width) {
        ceil(
          text.boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil
          ).height)
      }
    }
  }
  private(set) var font = PlatformFont.preferredFont(forTextStyle: .caption1)
  private var timeFont = PlatformFont.preferredFont(forTextStyle: .caption1)
  private var (primary, secondary) = (PlatformColor.clear, PlatformColor.clear)
  private(set) var lines: [Line] = []
  private(set) var restart = NSAttributedString()
  private(set) var stacked = false
  private var previousStyle: InspectorTaskAppearance?
  private var (weight, locale): (InterfaceTextWeight?, Locale?) = (nil, nil)
  private var layouts = BoundedCache<CGFloat, Geometry>(limit: 4)
  private var entries: [TaskHistoryLine] = []
  var lineHeight: CGFloat { font.lineHeight }
  func columns(for line: Line, in frame: CGRect, rtl: Bool) -> Columns {
    let gap = Theme.Spacing.small
    let time = CGRect(
      x: stacked ? 6 + gap : frame.maxX - line.timeWidth,
      y: stacked ? frame.maxY - lineHeight : frame.minY, width: line.timeWidth, height: lineHeight)
    let label = CGRect(
      x: 6 + gap, y: frame.minY,
      width: max(0, frame.width - 6 - 2 * gap - (stacked ? 0 : time.width)),
      height: frame.height - (stacked ? lineHeight + gap : 0))
    let dot = CGRect(x: 0, y: frame.minY + ceil(font.ascender) - 6, width: 6, height: 6)
    return Columns(
      dot: directedFrame(dot, in: frame.width, rtl: rtl),
      label: directedFrame(label, in: frame.width, rtl: rtl),
      time: directedFrame(time, in: frame.width, rtl: rtl))
  }
  func update(_ next: [TaskHistoryLine], environment: NativeViewContext) -> Bool {
    let style = InspectorTaskAppearance(environment, expanded: true, flashed: false)
    let ink = ThemeColor.primary.resolve(in: environment)
    let muted = Theme.secondary.resolve(in: environment)
    let restyle =
      style != previousStyle || weight != environment.legibilityWeight || primary != ink
      || secondary != muted || environment.locale != locale
    guard restyle || entries != next else { return false }
    if restyle {
      (previousStyle, primary, secondary) = (style, ink, muted)
      (locale, weight) = (environment.locale, environment.legibilityWeight)
      font = environment.font(.caption1)
      stacked = environment.dynamicTypeSize.isAccessibilitySize
      timeFont = .monospacedDigit(
        size: font.pointSize, weight: environment.legibilityWeight == .bold ? .bold : .regular)
      restart = NSAttributedString(
        string: String(localized: "Restarted", locale: environment.locale),
        attributes: [.font: environment.font(.caption2), .foregroundColor: secondary])
    }
    let previous = lines
    lines = next.enumerated().map { index, entry in
      !restyle && previous.indices.contains(index) && previous[index].entry == entry
        ? previous[index] : Line(entry, layout: self, environment: environment)
    }
    (entries, layouts) = (next, BoundedCache(limit: 4))
    return true
  }
  func geometry(width: CGFloat) -> Geometry {
    layouts.value(for: width) {
      var (frames, top): ([CGRect], CGFloat) = ([], 0)
      let (gap, separatorH, height) = (Theme.Spacing.small, ceil(restart.size().height), lineHeight)
      for line in lines {
        if line.entry.restarted { top += separatorH + gap }
        let labelW = max(1, width - 6 - 2 * gap - (stacked ? 0 : line.timeWidth))
        let rowH = max(height, line.messageHeight(width: labelW)) + (stacked ? height + gap : 0)
        frames.append(CGRect(x: 0, y: top, width: width, height: rowH))
        top += rowH + gap
      }
      return Geometry(frames: frames, height: max(0, top - gap))
    }
  }
}
struct TaskProgressSegment: Identifiable, Equatable {
  let id: String
  let number: Int
  let name: String
  let state: TaskState
  let stateLabel: String?
  let action: TaskMenuItem?
  init(_ task: TaskRowState) {
    (id, number, name) = (task.id, Int(task.number), task.name)
    (state, stateLabel, action) = (task.state, task.stateLabel, nil)
  }
  init(_ step: WorkflowStepState) {
    (id, number, name) = (step.id, step.number, step.name)
    (state, stateLabel, action) = (step.state ?? .waiting, nil, step.action)
  }
  var label: String { "Task \(number), \(name)" + (stateLabel.map { ": \($0)" } ?? "") }
  func help(count: Int) -> String {
    "Task \(number) of \(count): \(name)" + (stateLabel.map { " · \($0)" } ?? "")
  }
}
struct TaskProgressStrip {
  let segments: [TaskProgressSegment]
  let prefix: String
  let open: (String) -> Void
  var perform: ((String, TaskMenuAction) -> Void)?
  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let strip = TaskProgressView(frame: .zero)
    strip.show(self, environment: context)
    return SizedContent(strip, height: 14)
  }
  func update(_ view: NativeView, in context: NativeViewContext) {
    ((view as? SizedContent)?.content as? TaskProgressView)?.show(self, environment: context)
  }
  var gap: CGFloat { segments.count > 16 ? 1 : 3 }
  func frame(at index: Int, in bounds: CGRect, rightToLeft: Bool) -> CGRect {
    let count = CGFloat(segments.count)
    guard count > 0 else { return .zero }
    let gap = min(gap, bounds.width / (2 * count))
    let width = (bounds.width - (count - 1) * gap) / count
    let offset = CGFloat(index) * (width + gap)
    return CGRect(
      x: rightToLeft ? bounds.maxX - offset - width : bounds.minX + offset, y: bounds.minY,
      width: width, height: bounds.height)
  }
}
