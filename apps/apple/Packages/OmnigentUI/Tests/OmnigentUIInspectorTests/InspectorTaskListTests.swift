import SwiftUI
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
      cell.show(step, expanded: false, flashed: false, environment: EnvironmentValues(), width: 320)
      let buttons = cell.subviews.compactMap { $0 as? NSButton }
      let marker = try #require(
        buttons.first { $0.accessibilityIdentifier() == "tasks-row-show-build" })
      let history = try #require(
        buttons.first { $0.accessibilityIdentifier() == "tasks-row-history-build" })
      let menu = try #require(
        buttons.first { $0.accessibilityIdentifier() == "tasks-row-menu-build" })
      #expect(!history.isHidden && !menu.isHidden)
      cell.show(
        replacement, expanded: false, flashed: false, environment: EnvironmentValues(), width: 320)
      #expect(history.isHidden && menu.isHidden)
      #expect(marker.accessibilityIdentifier() == "tasks-row-show-review")
      marker.performClick(nil)
    #else
      let cell = MobileInspectorTaskCell(style: .default, reuseIdentifier: "task")
      cell.open = { opened.append($0) }
      cell.show(step, expanded: false, flashed: false, in: EnvironmentValues())
      let buttons = try #require(cell.accessibilityElements as? [UIButton])
      let marker = try #require(
        buttons.first { $0.accessibilityIdentifier == "tasks-row-show-build" })
      let history = try #require(
        buttons.first { $0.accessibilityIdentifier == "tasks-row-history-build" })
      let menu = try #require(
        buttons.first { $0.accessibilityIdentifier == "tasks-row-menu-build" })
      #expect(!history.isHidden && menu.menu?.children.count == 1)
      cell.show(replacement, expanded: false, flashed: false, in: EnvironmentValues())
      #expect(history.isHidden && menu.isHidden && menu.menu == nil)
      #expect(marker.accessibilityIdentifier == "tasks-row-show-review")
      marker.sendActions(for: .touchUpInside)
    #endif
    #expect(opened == ["review"])
  }
}
