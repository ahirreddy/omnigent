import Foundation
import OmnigentPlatform
import Testing

@testable import OmnigentUIComponents

#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  @testable import OmnigentUITestSupport
#else
  import UIKit
#endif

/// The Tasks tab as the web's `TasksPanel` draws it.
@Suite("Inspector: the Tasks tab", .serialized)
@MainActor
struct InspectorTasksPanelTests {
  private static let started = Date(timeIntervalSince1970: 1_795_080_500)

  private static var plan: TaskListState {
    TaskListState(
      planName: "Ship the JSON flag", updatedAt: started, summary: "2 of 4 finished",
      counts: [
        TaskCountLine(state: .running, text: "1 running"),
        TaskCountLine(state: .failed, text: "1 failed"),
      ],
      canStop: true, fromPlan: true,
      rows: [
        TaskRowState(
          id: "build", number: 1, name: "Build", state: .done, stateLabel: "Done",
          detail: .text("Compiled"), endedAt: started, markerRowID: "row_build",
          history: [
            TaskHistoryLine(
              id: "s1", label: "Started", state: .running, text: nil, date: started,
              restarted: false),
            TaskHistoryLine(
              id: "s2", label: "Done", state: .done, text: "Compiled", date: started,
              restarted: false),
          ]),
        TaskRowState(
          id: "test", number: 2, name: "Run the tests", state: .running, stateLabel: "Running",
          detail: .text("Running the suite"), runningSince: started,
          action: TaskMenuItem(kind: .stop, title: "Stop")),
        TaskRowState(
          id: "docs", number: 3, name: "Update the docs", state: .failed, stateLabel: "Failed",
          detail: .text("Lint broke"), action: TaskMenuItem(kind: .retry, title: "Retry")),
        TaskRowState(
          id: "ship", number: 4, name: "Ship it", state: .waiting, stateLabel: "Not started",
          detail: .cantStart(failed: "Update the docs"),
          dependsOn: ["Run the tests", "Update the docs"]),
      ])
  }

  @Test("Times read as the web writes them")
  func times() {
    #expect(TaskTimes.duration(8) == "8s")
    #expect(TaskTimes.duration(106) == "1m 46s")
    #expect(TaskTimes.duration(120) == "2m")
    #expect(TaskTimes.duration(3_720) == "1h 2m")
    #expect(TaskTimes.duration(0.2) == "1s")
    let now = Date(timeIntervalSince1970: 1_795_080_500)
    #expect(TaskTimes.ago(now.addingTimeInterval(-20), now: now) == "just now")
    #expect(TaskTimes.ago(now.addingTimeInterval(-180), now: now) == "3m ago")
    #expect(TaskTimes.started(now, now: now) == "Started just now")
    #expect(TaskTimes.started(now.addingTimeInterval(-7_200), now: now) == "Started 2h ago")
    #expect(TaskTimes.names(["A"]) == "A")
    #expect(TaskTimes.names(["A", "B", "C"]) == "A, B and C")
    #expect(TaskTimes.names([]).isEmpty)
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    let today = TaskTimes.stamp(now, now: now, calendar: calendar)
    #expect(!today.contains(","), "today shows only the time: \(today)")
    let earlier = TaskTimes.stamp(
      now.addingTimeInterval(-86_400 * 400), now: now, calendar: calendar)
    #expect(earlier.contains(","), "another year shows the date: \(earlier)")
  }

  @Test("Task details preserve their status emphasis, dependencies, and relative start")
  func detailWords() {
    let start = Self.started
    let now = start.addingTimeInterval(106)
    func check(_ line: TaskDetailLine, lead: String? = nil, rest: String, tint: ThemeColor? = nil) {
      let words = line.words(at: now)
      #expect(words.lead == lead)
      #expect(words.rest == rest)
      #expect(words.tint == tint)
    }
    check(.text("Compiled"), rest: "Compiled")
    check(.cantStart(failed: "Build"), lead: "Can't start", rest: " · Build failed")
    check(.ready(goal: nil), lead: "Ready", rest: "", tint: .controlTint)
    check(.ready(goal: "Ship"), lead: "Ready", rest: " · Ship", tint: .controlTint)
    check(
      .waitingForYou(text: "Pick a target"), lead: TaskTimes.waitingForYou,
      rest: " · Pick a target",
      tint: Theme.brandAccent)
    check(.started(since: start, text: nil), rest: "Started 1m ago")
    check(.started(since: start, text: "Compiling"), rest: "Started 1m ago · Compiling")
  }

  @Test("Colors and symbols follow each state")
  func styles() {
    #expect(TaskStyle.symbol(.stop) == "stop.fill")
    #expect(TaskStyle.symbol(.retry) == "arrow.counterclockwise")
    #expect(TaskStyle.symbol(.run) == "play.fill")
    #expect(TaskStyle.tint(.needsInput) == .system(.systemPink))
    #expect(TaskStyle.segment(.done) == .system(.systemGreen))
  }

  #if os(macOS)
    private final class Calls {
      var log: [String] = []
    }

    private func screen(_ state: TasksPanelState, calls: Calls, taskToShow: String? = nil)
      -> OffscreenWindow<NSView>
    {
      SystemSideEffects.reset()
      let content = TasksPanelContent(
        state: state, taskToShow: taskToShow,
        perform: { calls.log.append("\($0.rawValue) \($1.id)") },
        stop: { calls.log.append("stop") }, continuePlan: { calls.log.append("continue") },
        showInChat: { calls.log.append("chat \($0)") }, retry: { calls.log.append("retry") },
        shown: { calls.log.append("shown") })
      return OffscreenWindow(TasksPanel(content: content).makeView(), width: 420, height: 640)
    }

    @Test("A plan shows its name, summary, and each task's state and line")
    func planRows() throws {
      let calls = Calls()
      let shown = screen(.loaded(Self.plan), calls: calls)
      defer { shown.close() }
      #expect(shown.allViews.compactMap { $0 as? MacTaskRowTextView }.count == Self.plan.rows.count)
      #expect(try shown.shows("Ship the JSON flag"))
      #expect(try shown.shows("2 of 4 finished"))
      #expect(try shown.shows("1 running"))
      #expect(try shown.shows("Run the tests"))
      #expect(try shown.shows("Running the suite"))
      #expect(try shown.shows("Can't start"))
      #expect(try shown.shows("Update the docs failed"))
      #expect(try shown.shows("Updated"))
      let table = try #require(shown.allViews.compactMap { $0 as? NSTableView }.first)
      #expect(table.delegate?.tableView?(table, viewFor: nil, row: table.numberOfRows) == nil)
      let header = try #require(shown.allViews.compactMap { $0 as? MacTaskHeaderCell }.first)
      let stop = try #require(
        header.subviews.first {
          $0.accessibilityIdentifier() == "tasks-plan-stop"
        } as? NSButton)
      try shown.click(stop)
      #expect(calls.log == ["stop"])
    }

    @Test("A stopping run shows Stopping in Stop's place, and nothing to press")
    func stopping() throws {
      var list = Self.plan
      list.canStop = false
      list.isStopping = true
      let shown = screen(.loaded(list), calls: Calls())
      defer { shown.close() }
      #expect(try shown.shows("Stopping\u{2026}"))
      let running = screen(.loaded(Self.plan), calls: Calls())
      defer { running.close() }
      #expect(try !running.shows("Stopping\u{2026}"))
      // The only button missing is Stop's.
      let buttons = { (screen: OffscreenWindow<NSView>) in
        screen.allViews.filter { $0 is NSButton }.count
      }
      #expect(buttons(shown) == buttons(running) - 1)
    }

    @Test("Loading, a failed read, and no tasks each say so")
    func readStates() throws {
      let calls = Calls()
      let loading = screen(.loading, calls: calls)
      defer { loading.close() }
      #expect(loading.allViews.contains { $0 is NSProgressIndicator })
      let failed = screen(.failed("Couldn't load the session's tasks. Gone."), calls: calls)
      defer { failed.close() }
      #expect(try failed.shows("Couldn't load the session's tasks. Gone."))
      try failed.clickControl(at: 0)
      #expect(calls.log == ["retry"])
      let empty = screen(.empty, calls: calls)
      defer { empty.close() }
      #expect(try empty.shows("No tasks yet"))
      #expect(try empty.shows("Tasks show up here when the agent makes a to-do list."))
    }

    @Test("A task with a chat marker shows it in the chat, and a marker's task is shown once")
    func showInChat() async throws {
      let calls = Calls()
      let shown = screen(.loaded(Self.plan), calls: calls, taskToShow: "docs")
      defer { shown.close() }
      await shown.settleTasks()
      #expect(calls.log.contains("shown"), "the tab took the task to show")
      calls.log.removeAll()
      let row = try #require(
        shown.allViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == "tasks-row-show-build"
        })
      try shown.click(row)
      #expect(calls.log == ["chat row_build"])
    }
  #endif
}

#if os(macOS)
  extension InspectorTasksPanelTests {
    private func headerSource(_ plan: TaskListState, calls: Calls, reason: String? = nil)
      -> InspectorTaskList
    {
      var content = TasksPanelContent(
        state: .loaded(plan), stop: { calls.log.append("stop") },
        continuePlan: { calls.log.append("continue") })
      content.graph = WorkflowGraphState(steps: [], edges: [], rows: 0, columns: 0)
      content.saveAsWorkflow = WorkflowSaveSource(
        initialName: plan.planName ?? "", disabledReason: reason, save: { _ in })
      return InspectorTaskList(
        list: plan, content: content,
        rows: InspectorTaskRows(plan.rows, expanded: [], showsWorkflows: false),
        jump: nil, expanded: [], select: { calls.log.append($0) }, toggle: { _ in },
        openGraph: { calls.log.append("graph") }, saveWorkflow: { calls.log.append("save") })
    }

    @Test("The retained plan controls use the latest actions, run state and save restriction")
    func headerActions() throws {
      let cell = MacTaskHeaderCell()
      let old = Calls()
      let calls = Calls()
      var plan = Self.plan
      func show(_ calls: Calls, reason: String? = nil) {
        cell.show(
          headerSource(plan, calls: calls, reason: reason), environment: NativeViewContext(),
          width: 420)
      }
      func control(_ id: String) -> NSView? {
        cell.subviews.first { $0.accessibilityIdentifier() == id }
      }
      show(old, reason: "Already saved")
      let button = try #require(control("tasks-plan-stop") as? NSButton)
      let graph = try #require(control("tasks-plan-graph") as? NSButton)
      let menu = try #require((control("tasks-plan-menu") as? NSPopUpButton)?.menu)
      let save = try #require(menu.items.last)
      let progress = try #require(control("tasks-progress") as? MacTaskProgressView)
      let first = try #require(progress.buttons.first)
      #expect(!save.isEnabled)
      #expect(save.toolTip == "Already saved")
      show(calls, reason: "Already saved")
      #expect(graph.accessibilityPerformPress())
      #expect(first.accessibilityPerformPress())
      plan.isStopping = true
      show(calls)
      #expect(control("tasks-plan-stop") == nil)
      #expect(control("tasks-plan-stopping") != nil)
      plan.isStopping = false
      plan.canStop = false
      plan.canContinue = true
      show(calls)
      #expect(control("tasks-plan-continue") === button)
      #expect(progress.buttons.first === first)
      #expect(save.isEnabled && save.toolTip == nil)
      #expect(button.accessibilityPerformPress())
      menu.performActionForItem(at: 1)
      #expect(old.log.isEmpty)
      #expect(calls.log == ["graph", "build", "continue", "save"])
    }

    @Test(
      "The plan wraps above the controls in a narrow inspector and follows the reading direction")
    func headerLayout() throws {
      let cell = MacTaskHeaderCell()
      let source = headerSource(Self.plan, calls: Calls())
      var environment = NativeViewContext()
      cell.show(source, environment: environment, width: 480)
      func control(_ id: String) throws -> NSView {
        try #require(cell.subviews.first { $0.accessibilityIdentifier() == id })
      }
      let title = try control("tasks-plan-name")
      let run = try control("tasks-plan-stop")
      let menu = try control("tasks-plan-menu")
      let summary = try control("tasks-summary")
      let progress = try control("tasks-progress")
      let wideHeight = summary.frame.height
      #expect(run.frame.maxX <= menu.frame.minX)
      cell.measure(width: 160)
      #expect(title.frame.maxY <= run.frame.minY)
      #expect(summary.frame.height > wideHeight)
      environment.layoutDirection = .rightToLeft
      cell.show(source, environment: environment, width: 160)
      #expect(menu.frame.maxX <= run.frame.minX)
      #expect(run.frame.maxY <= summary.frame.minY)
      #expect(summary.frame.maxY <= progress.frame.minY)
    }
  }
#endif
