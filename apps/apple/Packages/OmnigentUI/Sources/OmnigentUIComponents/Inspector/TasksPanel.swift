import CoreGraphics
import Foundation
import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif
struct TasksPanel {
  let content: TasksPanelContent
  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let panel = TaskPanelContent()
    update(panel, in: context)
    return panel
  }
  func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? TaskPanelContent)?.show(content, in: context)
  }
}
extension NativeViewContext {
  private enum TaskMarkerTag {}
  /// How task markers link to the Tasks tab; `nil` leaves them plain text.
  public var taskMarkerLinks: TaskMarkerLinks? {
    get { self[NilContextKey<TaskMarkerTag, TaskMarkerLinks>.self] }
    set { self[NilContextKey<TaskMarkerTag, TaskMarkerLinks>.self] = newValue }
  }
}
private final class TaskPanelContent: NativeSlot {
  private var (source, ctx): (TasksPanelContent?, NativeViewContext) = (nil, .init())
  private var (expanded, jump): (Set<String>, TaskListJump?) = ([], nil)
  private var (clearFlash, loading): (Task<Void, Never>?, Task<Void, Never>?) = (nil, nil)
  private var (loadedAt, lastRequest, sheet): (Date?, String?, NativeSheet?) = (nil, nil, nil)
  override init(frame: CGRect) {
    super.init(frame: frame)
    identify("tasks-panel")
    attachmentDidChange = { [weak self] in if $0 { self?.loadRun() } else { self?.cancelLoad() } }
  }
  isolated deinit {
    loading?.cancel()
    clearFlash?.cancel()
  }
  func show(_ next: TasksPanelContent, in context: NativeViewContext) {
    (source, ctx) = (next, context.setting(\.presentationAnchor, self))
    if case .loaded(let list) = next.state {
      expanded.formIntersection(list.rows.map(\.id))
      let changed = lastRequest != next.taskToShow
      lastRequest = next.taskToShow
      if let request = next.taskToShow, changed {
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
        contentLabel(message, font: ctx.font(.callout), color: .secondaryText),
        ContentAction("Retry", in: ctx, action: source.retry).named("tasks-retry"))
    case .empty:
      let suffix = source.runWorkflow == nil ? "." : " or you run a workflow."
      let msg = "Tasks show up here when the agent makes a to-do list\(suffix)"
      let runBtn = source.runWorkflow.map { workflow in
        ContentAction("Run a workflow", in: ctx) { [weak self] in
          self?.sheet = self?.ctx.presentSheet("Run a workflow", showsDone: false) { sheet in
            RunWorkflowSheet(source: workflow, close: sheet.dismiss).makeView(in: sheet)
          }
        }.named("tasks-run-workflow")
      }
      return inspectorCentered(
        vCol(
          [
            contentIcon("checklist", size: 36),
            contentLabel("No tasks yet", font: ctx.font(.headline)),
            contentLabel(msg, font: ctx.font(.body), color: .secondaryText), runBtn,
          ], alignment: .center)
      ).named("tasks-empty")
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
        self?.expanded.toggle(id)
        self?.reload()
      }, openGraph: { [weak self] in self?.openGraph() },
      saveWorkflow: { [weak self] in self?.saveWorkflow() })
    reuse(InspectorTaskListView.init).update(tasks, environment: ctx)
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
    (loadedAt, loading) = (list.updatedDate, Task { await read() })
  }
  private func cancelLoad() {
    loading?.cancel()
    loading = nil
  }
  private func saveWorkflow() {
    guard let workflow = source?.saveAsWorkflow else { return }
    sheet = ctx.presentSheet("Save as workflow", showsDone: false) { sheet in
      SaveWorkflowSheet(source: workflow, close: sheet.dismiss).makeView(in: sheet)
    }
  }
  private func openGraph() {
    guard let graph = source?.graph, case .loaded(let list) = source?.state else { return }
    let title = list.planName ?? "Plan"
    sheet = ctx.presentSheet(title, size: CGSize(width: 720, height: 580), showsDone: false) {
      sheet in
      let done = ContentAction("Done", in: sheet, action: sheet.dismiss)
      done.setCancelKey()
      let header = NativeStack.spread(
        contentLabel(title, font: sheet.font(.headline)), [done], spacing: Space.medium)
      let stack = vCol(Space.medium, insets: .large, [header])
      stack.append(WorkflowStepsGraph(graph: graph).makeView(in: sheet), share: 1)
      return stack.named("tasks-graph-sheet")
    }
  }
}
extension TaskDetailLine {
  func words(at date: Date) -> (lead: String?, tint: ThemeColor?, rest: String) {
    switch self {
    case .text(let text): (nil, nil, text)
    case .cantStart(let failed): ("Can't start", nil, " · \(failed) failed")
    case .ready(let goal): ("Ready", .controlTint, goal.map { " · \($0)" } ?? "")
    case .waitingForYou(let text): (TaskTimes.waitingForYou, Theme.brandAccent, " · \(text)")
    case .started(let startedAt, let text):
      (
        nil, nil,
        TaskTimes.started(Date(timeIntervalSince1970: TimeInterval(startedAt)), now: date)
          + (text.map { " · \($0)" } ?? "")
      )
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
    let (style, text) = (state.glyph(number: number), String(number))
    let tint = context.tint(style.tint)
    if let symbol = style.symbol { return contentIcon(symbol, size: 18, color: tint) }
    let font = NativeFont.monospacedDigit(
      size: max(5, min(10, 21 / CGFloat(text.count))), weight: .medium)
    let center = NativeStack(alignment: .center)
    center.appendSpace()
    center.append(contentLabel(text, font: font, color: tint, lines: 1))
    center.appendSpace()
    center.setSurface(border: tint, borderWidth: 1, cornerRadius: 9)
    return SizedContent(center, width: 18, height: 18)
  }
}
nonisolated enum TaskStyle {
  private static let segmentColors: [TaskState: ThemeColor] = [
    .waiting: .primary.opacity(0.1), .ready: ThemeColor.controlTint.opacity(0.25),
    .running: .controlTint, .stopped: .system(.systemGray), .needsInput: .system(.systemPink),
    .done: .system(.systemGreen), .failed: .system(.systemRed),
  ]
  private static let tintColors: [TaskState: ThemeColor] = [
    .needsInput: .system(.systemPink), .running: .controlTint, .ready: .controlTint,
    .failed: .system(.systemRed),
  ]
  static func segment(_ state: TaskState) -> ThemeColor {
    segmentColors[state] ?? .primary.opacity(0.1)
  }
  static func tint(_ state: TaskState) -> ThemeColor { tintColors[state] ?? .secondary }
  static func symbol(_ action: TaskMenuAction) -> String {
    action == .stop ? "stop.fill" : (action == .retry ? "arrow.counterclockwise" : "play.fill")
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
    let fmt: Date.FormatStyle =
      sameYear ? .dateTime.month(.abbreviated).day() : .dateTime.month(.abbreviated).day().year()
    return "\(date.formatted(fmt)), \(time)"
  }
  static func names(_ names: [String]) -> String {
    guard let last = names.last else { return "" }
    return names.count == 1 ? last : "\(names.dropLast().joined(separator: ", ")) and \(last)"
  }
}
struct InspectorTaskList {
  let (list, content, rows, jump, expanded):
    (
      TaskListState, TasksPanelContent, InspectorTaskRows, TaskListJump?, Set<String>
    )
  let (select, toggle): ((String) -> Void, (String) -> Void)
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
    var (ids, tasks): ([ID], [String: TaskRowState]) = ([.header], [:])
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
    if state == .running { return ThemeColor.controlTint.opacity(0.06) }
    return state == .needsInput ? ThemeColor.system(.systemPink).opacity(0.06) : .system(.clear)
  }
  func timestamp(at date: Date) -> String? {
    endedDate.map { TaskTimes.stamp($0, now: date) }
      ?? runningSince.map { TaskTimes.duration(date.timeIntervalSince($0)) }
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
  enum Run: Equatable { case none, stop, stopping, resume }
  let (planName, saveDisabledReason, paused): (String?, String?, String?)
  let updatedAt: Date?
  let run: Run
  let (showsGraph, showsSave): (Bool, Bool)
  private let title: String
  private let counts: [TaskCountLine]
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
  func summary(in env: NativeViewContext) -> NSAttributedString {
    let (regular, medium) = (env.font(.callout), env.font(.callout, weight: .medium))
    func part(_ text: String, _ tint: ThemeColor, font: PlatformFont) -> NSAttributedString {
      prText(text, font: font, color: env.tint(tint))
    }
    let result = NSMutableAttributedString(attributedString: part(title, .primary, font: medium))
    let sep = part(" · ", Theme.secondary, font: regular)
    for count in counts {
      result.append(sep)
      result.append(part(count.text, TaskStyle.tint(count.state), font: medium))
    }
    if let paused {
      result.append(sep)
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
    let next = date.map { sloc("Updated \(TaskTimes.ago($0, now: .now))") }
    guard label != next else { return }
    label = next
    changed(next)
  }
}
private final class InspectorTaskListView: NativeLayoutView {
  let list = NativeListView<Int, InspectorTaskRows.ID>(
    style: .plain, rowHeight: .automatic(estimated: platformValue(mac: 38, ios: 52)))
  private var (source, environment): (InspectorTaskList?, NativeViewContext) = (nil, .init())
  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(list)
    list.configureNonSelectable(separators: false)
    list.contentInsets = .init(bottom: Space.medium)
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
      MainRunLoop.onMain { [weak self] in
        if let self, source?.jump == jump { list.reveal(.task(jump.id), position: .center) }
      }
    #else
      list.reveal(.task(jump.id), position: .center)
    #endif
  }
  private func configure(_ view: NativeView, id: InspectorTaskRows.ID, width: CGFloat) {
    guard let source else { return }
    switch id {
    case .header: (view as? TaskHeaderCell)?.show(source, environment: environment, width: width)
    case .task(let key):
      guard let row = source.rows.tasks[key], let cell = view as? TaskRowCell else { return }
      cell.show(
        row, expanded: source.expanded.contains(key), flashed: source.jump?.id == key,
        hasMarker: source.hasMarker(key), environment: environment, width: width)
      cell.open = { [weak self] in self?.source?.showInChat($0) }
      cell.toggle = { [weak self] in self?.source?.toggle($0) }
      cell.perform = { [weak self] in self?.source?.perform($0, action: $1) }
    case .history(let key), .formattedHistory(let key):
      if let row = source.rows.tasks[key] {
        (view as? TaskHistoryCell)?.show(row, environment: environment, width: width)
      }
    case .workflows: (view as? TaskSlotCell)?.show(source, in: environment, width: width)
    }
  }
}
private final class TaskHistoryCell: InspectorAutoRow {
  private let card = vCol(Space.small, insets: .medium)
  private let (dependencies, goalSlot) = (NativeLabel(), NativeSlot())
  private let (events, empty) = (TaskHistoryDocument(), NativeLabel())
  private var (displayed, rtl): ((TaskRowState, InspectorRenderKey)?, Bool) = (nil, false)
  override var defaultRowHeight: CGFloat { 1 }
  override init(frame: CGRect) {
    super.init(frame: frame)
    card.configureSemanticGroup()
    card.setViews([dependencies, goalSlot, events, empty])
    card.sizeDidChange = { [weak self] in if let self { refreshRow(width: bounds.width) } }
    addSubview(card)
  }
  func show(_ row: TaskRowState, environment env: NativeViewContext, width: CGFloat) {
    let nextKey = InspectorRenderKey(env)
    let same = displayed?.0.id == row.id
    if displayed?.0 != row || displayed?.1 != nextKey {
      (displayed, rtl) = ((row, nextKey), env.isRightToLeft)
      if let text = row.goal, !text.isEmpty {
        let desc = StepDescription(text: text)
        goalSlot.mountOrUpdate(
          keeping: same, make: { desc.makeView(in: env) }, update: { desc.update($0, in: env) })
        goalSlot.isHidden = false
      } else {
        goalSlot.display(nil)
      }
      events.show(row.history, environment: env)
      (events.isHidden, empty.isHidden) = (row.history.isEmpty, !row.history.isEmpty)
      dependencies.isHidden = row.dependsOn.isEmpty
      card.configureAccessibility(label: sloc("\(row.name) history"))
      card.setSurface(
        background: env.tint(.primary).withAlphaComponent(0.055),
        cornerRadius: Theme.Radius.small)
      if !dependencies.isHidden {
        let names = TaskTimes.names(row.dependsOn)
        set(dependencies, text: sloc("After \(names)"), emphasized: names, in: env)
      }
      if !empty.isHidden { set(empty, text: sloc("Nothing recorded yet."), in: env) }
      card.setAccessibleElements(
        ([dependencies, goalSlot, empty, events] as [NativeView]).filter { !$0.isHidden })
      invalidateMeasurement()
    }
    measure(width: width)
  }
  private func set(
    _ label: NativeLabel, text: String, emphasized: String? = nil, in env: NativeViewContext
  ) {
    let value = NSMutableAttributedString(
      attributedString: prText(text, font: env.font(.caption1), color: env.tint(Theme.secondary)))
    if let emphasized, let range = text.range(of: emphasized, options: .backwards) {
      value.addAttribute(
        .foregroundColor, value: env.tint(.primary), range: NSRange(range, in: text))
    }
    if label.attributedText != value { label.attributedText = value }
    label.align(rtl ? .right : .left)
  }
  private func cardMetrics(for width: CGFloat) -> (indent: CGFloat, cardW: CGFloat, cardH: CGFloat)
  {
    let indent = min(30, max(0, width - 4 * Space.medium - 40))
    let cardW = max(1, width - 2 * Space.medium - indent)
    let cardH = ceil(card.preferredSize(in: .init(width: cardW)).height)
    return (indent, cardW, cardH)
  }
  override func rowHeight(for width: CGFloat) -> CGFloat {
    cardMetrics(for: width).cardH + Space.small
  }
  override func layoutRow(in rect: CGRect) -> CGFloat {
    let (indent, cardW, cardH) = cardMetrics(for: rect.width)
    card.place(x: rtl ? Space.medium : Space.medium + indent, y: 0, width: cardW, height: cardH)
    return cardH + Space.small
  }
}
private final class TaskSlotCell: InspectorStackRow {
  private let rows: NativeSlot
  private var runID: String?
  override var defaultRowHeight: CGFloat { 1 }
  init() {
    let slot = NativeSlot()
    slot.configureAccessibility(id: "tasks-descendant-runs", label: "Workflow runs")
    rows = slot
    super.init(vCol(Space.large, insets: .medium, [contentDivider(), slot]))
    stack.sizeDidChange = { [weak self] in if let self { refreshRow(width: stack.frame.width) } }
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
}
struct TaskProgressSegment: Identifiable, Equatable {
  let (id, name, stateLabel): (String, String, String?)
  let number: Int
  let state: TaskState
  let action: TaskMenuItem?
  init(_ task: TaskRowState) {
    (id, number, name, state, stateLabel, action) = (
      task.id, Int(task.number), task.name, task.state, task.stateLabel, nil
    )
  }
  init(_ step: WorkflowStepState) {
    (id, number, name, state, stateLabel, action) = (
      step.id, step.number, step.name, step.state ?? .waiting, nil, step.action
    )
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
    let strip = TaskProgressView()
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
