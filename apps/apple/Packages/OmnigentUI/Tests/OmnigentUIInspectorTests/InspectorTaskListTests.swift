import OmnigentPlatform
import Testing

@testable import OmnigentUIComponents

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

@Suite("Native inspector task rows")
@MainActor
struct InspectorTaskListTests {
  private var step: TaskRowState {
    TaskRowState(
      id: "build", number: 1, name: "Build", state: .running, stateLabel: "Running",
      action: TaskMenuItem(kind: .stop, title: "Stop"), markerRowID: "build-marker")
  }

  @Test("Expanded history follows its task through reorders, removal, and native replacements")
  func historyFollowsIdentity() {
    var native = step
    native.id = "review"
    native.isNative = true
    let expanded: Set<String> = ["build", "review", "missing"]
    let visible = InspectorTaskRows([step, native], expanded: expanded, showsWorkflows: true)
    #expect(
      visible.ids == [.header, .task("build"), .history("build"), .task("review"), .workflows])
    let reordered = InspectorTaskRows(
      [native, step, step], expanded: expanded, showsWorkflows: false)
    #expect(reordered.ids == [.header, .task("review"), .task("build"), .history("build")])
    let filtered = InspectorTaskRows([native], expanded: expanded, showsWorkflows: false)
    #expect(filtered.ids == [.header, .task("review")])
    #expect(filtered.tasks["build"] == nil)
    let collapsed = InspectorTaskRows([step], expanded: [], showsWorkflows: false)
    #expect(collapsed.ids == [.header, .task("build")])
  }

  @Test("History keeps simple goals in native cells and preserves rich block controls")
  func historyRendering() {
    var row = step
    row.goal = "Review the **change**."
    let native = InspectorTaskRows([row], expanded: [row.id], showsWorkflows: false)
    #expect(native.ids.last == .history(row.id))
    row.goal = "```swift\nprint(1)\n```"
    let rich = InspectorTaskRows([row], expanded: [row.id], showsWorkflows: false)
    #expect(rich.ids.last == .formattedHistory(row.id))
  }

  @Test("History mirrors timestamps and stacks them at accessibility sizes")
  func historyLayout() throws {
    let events = TaskHistoryEventLayout()
    let entry = TaskHistoryLine(
      id: "id", label: "Ready", state: .ready, text: "Details", date: .now, restarted: false)
    var values = NativeViewContext()
    #expect(events.update([entry], environment: values))
    let line = try #require(events.lines.first)
    let frame = try #require(events.geometry(width: 220).frames.first)
    let left = events.columns(for: line, in: frame, rtl: false)
    let right = events.columns(for: line, in: frame, rtl: true)
    #expect(left.dot.minX == 0 && right.dot.maxX == frame.maxX)
    #expect(left.time.minX >= left.label.maxX && right.time.maxX <= right.label.minX)
    values.dynamicTypeSize = CatalogTextSize.accessibility2.native
    #expect(events.update([entry], environment: values))
    let tall = try #require(events.geometry(width: 220).frames.first)
    let stacked = events.columns(for: try #require(events.lines.first), in: tall, rtl: true)
    #expect(stacked.time.minY > stacked.label.maxY)
  }

  #if os(macOS)
    @Test("A task menu ignores actions left open across cell reuse")
    func pendingMenu() throws {
      let cell = MacInspectorTaskCell()
      var received: [String] = []
      cell.perform = { id, _ in received.append(id) }
      cell.show(step, expanded: false, flashed: false, environment: NativeViewContext(), width: 320)
      let menu = try #require(cell.actionMenu())
      let action = try #require(menu.items.first)
      #expect(action.title == "Stop")
      #expect(action.accessibilityIdentifier() == "tasks-row-stop-build")
      menu.performActionForItem(at: 0)
      var replacement = step
      replacement.id = "next"
      cell.show(
        replacement, expanded: false, flashed: false, environment: NativeViewContext(), width: 320)
      menu.performActionForItem(at: 0)
      #expect(received == ["build"])
    }
  #endif

  @Test("The task header follows the current plan controls and counts")
  func headerState() {
    var commands: [String] = []
    var state = TaskListState(
      planName: "Build", summary: "In progress",
      counts: [.init(state: .running, text: "1 running")],
      paused: "Paused", canStop: true, canContinue: true, rows: [step])
    var content = TasksPanelContent(
      state: .loaded(state), stop: { commands.append("stop") },
      continuePlan: { commands.append("continue") })
    content.saveAsWorkflow = WorkflowSaveSource(
      initialName: "Build", disabledReason: "Already saved"
    ) { _ in }
    func source() -> InspectorTaskList {
      InspectorTaskList(
        list: state, content: content,
        rows: InspectorTaskRows(state.rows, expanded: [], showsWorkflows: false),
        jump: nil, expanded: [], select: { commands.append($0) }, toggle: { _ in })
    }
    let running = source()
    #expect(
      running.header.summary(in: NativeViewContext()).string == "In progress · 1 running · Paused")
    #expect(running.header.showsSave && running.header.saveDisabledReason == "Already saved")
    running.progress.open(step.id)
    running.performRun(.stop)
    state.isStopping = true
    #expect(source().header.run == .stopping)
    source().performRun(.stop)
    source().performRun(.resume)
    state.isStopping = false
    state.canStop = false
    source().performRun(.resume)
    state.planName = nil
    #expect(source().header.run == .none && !source().header.showsSave)
    #expect(commands == ["build", "stop", "continue"])
  }

  @Test("The header clock clears stale dates and skips duplicate labels on reuse")
  func headerClock() {
    let clock = TaskHeaderClock()
    var labels: [String?] = []
    clock.changed = { labels.append($0) }
    let now = Date.now
    clock.update(now, visible: true)
    clock.update(now, visible: true)
    clock.update(now, visible: false)
    clock.update(nil, visible: false)
    #expect(labels.count == 2)
    #expect(labels.compactMap { $0 }.first?.hasPrefix("Updated ") == true)
    #expect(labels.last == .some(nil))
  }

  @Test("A menu dispatches only the current action and the latest row payload")
  func refreshedAction() {
    var updated = step
    updated.name = "Rebuild"
    updated.markerRowID = "new-marker"
    updated.action = TaskMenuItem(kind: .retry, title: "Retry")
    let current = InspectorTaskRows([updated], expanded: [], showsWorkflows: false)
    #expect(current.task(step.id, offering: .stop) == nil)
    #expect(current.task(step.id, offering: .retry) == updated)
    #expect(current.tasks[step.id]?.markerRowID == "new-marker")
    #expect(current.task("removed", offering: .retry) == nil)
  }

  @Test("The active clock yields to the completion stamp and repeated marker jumps are distinct")
  func timeAndRepeatedJump() {
    let start = Date(timeIntervalSince1970: 10_000)
    let now = start.addingTimeInterval(90)
    var row = step
    #expect(row.timestamp(at: now) == nil)
    row.runningSince = start
    #expect(row.timestamp(at: now) == "1m 30s")
    row.endedAt = now
    #expect(row.timestamp(at: now) == TaskTimes.stamp(now, now: now))
    let firstJump = TaskListJump(id: row.id)
    let nextJump = TaskListJump(id: row.id)
    #expect(firstJump != nextJump)
  }

  @Test("Reusing a task cell changes its marker, disclosure, menu and accessibility")
  func reuseControls() throws {
    var replacement = step
    replacement.id = "review"
    replacement.name = "Review"
    replacement.isNative = true
    replacement.markerRowID = "review-marker"
    replacement.action = nil
    var opened: [String] = []
    #if os(macOS)
      let cell = MacInspectorTaskCell()
      cell.open = { opened.append($0) }
      cell.show(step, expanded: false, flashed: false, environment: NativeViewContext(), width: 320)
      let buttons = cell.subviews.compactMap { $0 as? NSButton }
      let marker = try #require(
        buttons.first { $0.accessibilityIdentifier() == "tasks-row-show-build" })
      let history = try #require(
        buttons.first { $0.accessibilityIdentifier() == "tasks-row-history-build" })
      let menu = try #require(
        buttons.first { $0.accessibilityIdentifier() == "tasks-row-menu-build" })
      #expect(!history.isHidden && !menu.isHidden)
      cell.show(
        replacement, expanded: false, flashed: false, environment: NativeViewContext(), width: 320)
      #expect(history.isHidden && menu.isHidden)
      #expect(marker.accessibilityIdentifier() == "tasks-row-show-review")
      marker.performClick(nil)
    #else
      let cell = MobileInspectorTaskCell(style: .default, reuseIdentifier: "task")
      cell.open = { opened.append($0) }
      cell.show(step, expanded: false, flashed: false, in: NativeViewContext())
      let buttons = try #require(cell.accessibilityElements as? [UIButton])
      let marker = try #require(
        buttons.first { $0.accessibilityIdentifier == "tasks-row-show-build" })
      let history = try #require(
        buttons.first { $0.accessibilityIdentifier == "tasks-row-history-build" })
      let menu = try #require(
        buttons.first { $0.accessibilityIdentifier == "tasks-row-menu-build" })
      #expect(!history.isHidden && menu.menu?.children.count == 1)
      cell.show(replacement, expanded: false, flashed: false, in: NativeViewContext())
      #expect(history.isHidden && menu.isHidden && menu.menu == nil)
      #expect(marker.accessibilityIdentifier == "tasks-row-show-review")
      marker.sendActions(for: .touchUpInside)
    #endif
    #expect(opened == ["review"])
  }
}
