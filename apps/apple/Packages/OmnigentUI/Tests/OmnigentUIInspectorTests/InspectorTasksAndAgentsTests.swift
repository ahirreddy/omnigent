import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import Testing

@testable import OmnigentUIComponents

#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading

  @testable import OmnigentUITestSupport
#endif

@Suite("Inspector tasks and agent tree cross-platform rules")
@MainActor
struct InspectorTasksAndAgentsLogicTests {
  private var step: TaskRowState {
    TaskRowState(
      id: "build", number: 1, name: "Build", state: .running, stateLabel: "Running",
      action: TaskMenuItem(kind: .stop, title: "Stop"), markerRowID: "build-marker")
  }

  @Test("Task list rows preserve expanded history across reorders, update header actions, and switch active clock to end stamp")
  func taskRowsAndHeaderState() {
    var native = step
    native.id = "review"
    native.isNative = true
    let expanded: Set<String> = ["build", "review", "missing"]
    let visible = InspectorTaskRows([step, native], expanded: expanded, showsWorkflows: true)
    #expect(visible.ids == [.header, .task("build"), .history("build"), .task("review"), .workflows])
    let reordered = InspectorTaskRows([native, step], expanded: expanded, showsWorkflows: false)
    #expect(reordered.ids == [.header, .task("review"), .task("build"), .history("build")])

    var richRow = step
    richRow.goal = "```swift\nprint(1)\n```"
    #expect(
      InspectorTaskRows([richRow], expanded: [richRow.id], showsWorkflows: false).ids.last
        == .formattedHistory(richRow.id))

    var commands: [String] = []
    var state = TaskListState(
      planName: "Build", summary: "In progress",
      counts: [.init(state: .running, text: "1 running")],
      paused: "Paused", canStop: true, canContinue: true, rows: [step])
    var content = TasksPanelContent(
      state: .loaded(state), stop: { commands.append("stop") },
      continuePlan: { commands.append("continue") })
    content.saveAsWorkflow = WorkflowSaveSource(
      initialName: "Build", disabledReason: "Already saved") { _ in }
    func source() -> InspectorTaskList {
      InspectorTaskList(
        list: state, content: content,
        rows: InspectorTaskRows(state.rows, expanded: [], showsWorkflows: false),
        jump: nil, expanded: [], select: { commands.append($0) }, toggle: { _ in })
    }
    let running = source()
    #expect(running.header.showsSave && running.header.saveDisabledReason == "Already saved")
    running.progress.open(step.id)
    running.performRun(.stop)
    state.isStopping = true
    #expect(source().header.run == .stopping)
    state.isStopping = false
    state.canStop = false
    source().performRun(.resume)
    #expect(commands == ["build", "stop", "continue"])

    var updated = step
    updated.menuItem = TaskMenuItem(kind: .retry, title: "Retry")
    let refreshed = InspectorTaskRows([updated], expanded: [], showsWorkflows: false)
    #expect(refreshed.task(step.id, offering: .stop) == nil)
    #expect(refreshed.task(step.id, offering: .retry) == updated)

    let start = Date(timeIntervalSince1970: 10_000)
    let now = start.addingTimeInterval(90)
    var timed = step
    timed.runningSince = start
    #expect(timed.timestamp(at: now) == "1m 30s")
    timed.endedDate = now
    #expect(timed.timestamp(at: now) == TaskTimes.stamp(now, now: now))
  }

  @Test("Agent tree folding hides descendants only, list snapshots stay stable, and graph centers parents")
  func agentTreeStateAndLayout() throws {
    let nodes = [
      AgentTreeNode(id: "root", name: "Claude Code", childCount: 2),
      AgentTreeNode(id: "a", parentID: "root", depth: 1, name: "a", childCount: 1),
      AgentTreeNode(id: "a1", parentID: "a", depth: 2, name: "a1"),
      AgentTreeNode(id: "b", parentID: "root", depth: 1, name: "b"),
    ]
    let state = AgentTreeState(nodes: nodes, currentID: "a1")
    #expect(state.visible(collapsed: ["a"]).map(\.id) == ["root", "a", "b"])
    #expect(state.visible(collapsed: ["root"]).map(\.id) == ["root"])

    var snapshot = AgentTreeState(nodes: nodes + [nodes[1]], currentID: "a", errorMessage: "Offline")
    #expect(
      snapshot.listRows(collapsed: ["a"]).map(\.id) == [
        .error, .agent("root"), .agent("a"), .agent("b"),
      ])
    snapshot.nodes = [nodes[0]]
    snapshot.errorMessage = nil
    #expect(snapshot.listRows(collapsed: []).map(\.id) == [.agent("root"), .hint])

    let layout = AgentTreeLayout.layout(nodes)
    let root = try #require(layout.centers["root"])
    let first = try #require(layout.centers["a"])
    let second = try #require(layout.centers["b"])
    let grandchild = try #require(layout.centers["a1"])
    #expect(root.x == (first.x + second.x) / 2)
    #expect(grandchild.x == first.x)
    #expect(AgentTreeLayout.layout([]).size == .zero)
  }
}

#if os(macOS)
  @Suite("Inspector Tasks panel", .serialized)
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
            detail: .text("Compiled"), endedAt: started, markerRowID: "row_build"),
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

    private func screen(
      _ state: TasksPanelState, log: EditedValue<[String]>, taskToShow: String? = nil
    ) -> OffscreenWindow<NSView> {
      SystemSideEffects.reset()
      let content = TasksPanelContent(
        state: state, taskToShow: taskToShow,
        perform: { log.value.append("\($0.rawValue) \($1.id)") },
        stop: { log.value.append("stop") }, continuePlan: { log.value.append("continue") },
        showInChat: { log.value.append("chat \($0)") }, retry: { log.value.append("retry") },
        shown: { log.value.append("shown") })
      return OffscreenWindow(TasksPanel(content: content).makeView(), width: 420, height: 640)
    }

    @Test("Tasks panel renders plan rows, stops run, shows read/stopping states, and jumps to chat marker")
    func planRowsStatesAndChatJump() async throws {
      let log = EditedValue([String]())
      let shown = screen(.loaded(Self.plan), log: log, taskToShow: "docs")
      defer { shown.close() }
      await shown.settleTasks()
      #expect(log.value.contains("shown"))
      #expect(try shown.shows("Ship the JSON flag") && shown.shows("Run the tests"))
      #expect(try shown.shows("Update the docs failed"))

      let stop = try #require(
        shown.allViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == "tasks-plan-stop"
        })
      try shown.click(stop)
      let chatMarker = try #require(
        shown.allViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == "tasks-row-show-build"
        })
      try shown.click(chatMarker)
      #expect(log.value.suffix(2) == ["stop", "chat row_build"])

      var stoppingList = Self.plan
      stoppingList.canStop = false
      stoppingList.isStopping = true
      let stopping = screen(.loaded(stoppingList), log: EditedValue([]))
      defer { stopping.close() }
      #expect(try stopping.shows("Stopping\u{2026}"))

      let retryLog = EditedValue([String]())
      let failed = screen(.failed("Gone."), log: retryLog)
      defer { failed.close() }
      #expect(try failed.shows("Gone."))
      try failed.clickControl(at: 0)
      #expect(retryLog.value == ["retry"])

      let empty = screen(.empty, log: EditedValue([]))
      defer { empty.close() }
      #expect(try empty.shows("No tasks yet"))
    }

    @Test("Retained header controls and workflow progress segments dispatch current actions and jump to tasks")
    func headerControlsAndProgressJump() async throws {
      let oldLog = EditedValue([String]())
      let log = EditedValue([String]())
      var plan = Self.plan
      func source(_ target: EditedValue<[String]>, reason: String? = nil) -> InspectorTaskList {
        var content = TasksPanelContent(
          state: .loaded(plan), stop: { target.value.append("stop") },
          continuePlan: { target.value.append("continue") })
        content.graph = WorkflowGraphState(steps: [], edges: [], rows: 0, columns: 0)
        content.saveAsWorkflow = WorkflowSaveSource(
          initialName: plan.planName ?? "", disabledReason: reason, save: { _ in })
        return InspectorTaskList(
          list: plan, content: content,
          rows: InspectorTaskRows(plan.rows, expanded: [], showsWorkflows: false),
          jump: nil, expanded: [], select: { target.value.append($0) }, toggle: { _ in },
          openGraph: { target.value.append("graph") }, saveWorkflow: { target.value.append("save") })
      }

      let cell = MacTaskHeaderCell()
      cell.show(source(oldLog, reason: "Already saved"), environment: NativeViewContext(), width: 420)
      let button = try #require(
        cell.subviews.first { $0.accessibilityIdentifier() == "tasks-plan-stop" } as? NSButton)
      let graph = try #require(
        cell.subviews.first { $0.accessibilityIdentifier() == "tasks-plan-graph" } as? NSButton)
      let menu = try #require(
        (cell.subviews.first { $0.accessibilityIdentifier() == "tasks-plan-menu" } as? NSPopUpButton)?
          .menu)
      #expect(menu.items.last?.isEnabled == false)
      cell.show(source(log, reason: "Already saved"), environment: NativeViewContext(), width: 420)
      #expect(graph.accessibilityPerformPress())
      plan.canStop = false
      plan.canContinue = true
      cell.show(source(log), environment: NativeViewContext(), width: 420)
      #expect(menu.items.last?.isEnabled == true && button.accessibilityPerformPress())
      menu.performActionForItem(at: 1)
      #expect(oldLog.value.isEmpty && log.value == ["graph", "continue", "save"])

      let rows = (1...50).map { number in
        TaskRowState(
          id: "step-\(number)", number: number, name: "Check \(number)",
          state: .ready, stateLabel: "Ready")
      }
      let jumpScreen = OffscreenWindow(
        TasksPanel(
          content: TasksPanelContent(
            state: .loaded(TaskListState(summary: "Progress", fromPlan: true, rows: rows)))
        ).makeView(), width: 420, height: 400)
      defer { jumpScreen.close() }
      let strip = try #require(jumpScreen.allViews.compactMap { $0 as? MacTaskProgressView }.first)
      let segment = strip.buttons[44]
      #expect(jumpScreen.window.makeFirstResponder(segment))
      try jumpScreen.press(keyCode: 49, characters: " ")
      await jumpScreen.settleTasks()
      let table = try #require(jumpScreen.allViews.compactMap { $0 as? NSTableView }.first)
      #expect(NSLocationInRange(45, table.rows(in: table.visibleRect)))
    }

    @Test("Workflow run strip tracks reorders and rejects stale context menu actions")
    func workflowRunStrip() throws {
      var run = WorkflowRunRowState(
        id: "run", sessionID: "first", title: "Release", startedAt: .now,
        glyph: .running, stateLabel: "Running")
      run.steps = [
        WorkflowStepState(id: "build", number: 1, name: "Build"),
        WorkflowStepState(id: "test", number: 2, name: "Test"),
      ]
      run.steps[0].action = TaskMenuItem(kind: .stop, title: "Stop")
      var calls: [String] = []
      var actions = WorkflowDetailActions()
      actions.openTask = { calls.append("\($0) \($1)") }
      actions.taskAction = { calls.append("\($0) \($1) \($2.rawValue)") }
      let host = WorkflowRunStrip(run: run, actions: actions).makeView(in: .init())
      let screen = OffscreenWindow(host, width: 240, height: 80)
      defer { screen.close() }
      let strip = try #require(screen.allViews.compactMap { $0 as? MacTaskProgressView }.first)
      let button = strip.buttons[0]
      try screen.click(button)
      let stale = try #require(button.menu(for: NSEvent()))
      run.steps.reverse()
      run.id = "replacement"
      run.sessionID = "second"
      run.steps[1].action = TaskMenuItem(kind: .retry, title: "Retry")
      WorkflowRunStrip(run: run, actions: actions).update(host, in: .init())
      screen.settle()
      #expect(strip.buttons[1] === button && button.accessibilityPerformPress())
      stale.performActionForItem(at: 0)
      let currentMenu = try #require(button.menu(for: NSEvent()))
      currentMenu.performActionForItem(at: 0)
      #expect(calls == ["first build", "second build", "second build retry"])
    }
  }

  @Suite("Inspector Agents tree and graph", .serialized)
  @MainActor
  struct InspectorAgentTreeAndGraphTests {
    private let tree = AgentTreeState(
      nodes: [
        AgentTreeNode(
          id: "root", name: "Main", activity: .working, statusLabel: "Working", childCount: 2),
        AgentTreeNode(
          id: "child", parentID: "root", depth: 1, name: "Explorer", role: .explore,
          activity: .working, statusLabel: "Working", preview: "reading files", childCount: 1),
        AgentTreeNode(
          id: "grandchild", parentID: "child", depth: 2, name: "Reader", role: .docs,
          activity: .needsYou, statusLabel: "Needs you"),
        AgentTreeNode(
          id: "settled", parentID: "root", depth: 1, name: "Tester", role: .test, activity: .failed,
          statusLabel: "Failed", statusDetail: "tunnel closed", isSettled: true,
          routedModel: "fast-model"),
      ],
      currentID: "settled")

    private func button(_ id: String, in screen: OffscreenWindow<NSView>) throws -> NSButton {
      try #require(
        screen.allViews.compactMap { $0 as? NSButton }.first {
          !$0.isHiddenOrHasHiddenAncestor && $0.accessibilityIdentifier() == id
        })
    }

    private func showsRowText(_ text: String, in screen: OffscreenWindow<NSView>) -> Bool {
      screen.allViews.compactMap { $0 as? NSTextField }.contains {
        !$0.isHiddenOrHasHiddenAncestor && $0.stringValue == text
      }
    }

    @Test("Agent tree opens non-current chats, folds descendants, preserves live updates, and refreshes")
    func treeInteractions() async throws {
      let opened = EditedValue([String]())
      let refreshes = EditedValue(0)
      let actions = AgentTreeActions(
        open: { opened.value.append($0) }, refresh: { refreshes.value += 1 })
      let screen = OffscreenWindow(
        AgentTreePanel(state: tree, actions: actions).makeView(), width: 500, height: 500)
      defer { screen.close() }

      try screen.click(button("agents.child-child", in: screen))
      try screen.click(button("agents.main", in: screen))
      try screen.click(button("agents.child-settled", in: screen))  // current agent ignored
      #expect(opened.value == ["child", "root"])

      try screen.clickControl(at: 0)
      #expect(refreshes.value == 1)

      let explorer = try button("agents.child-child", in: screen)
      try screen.click(button("agents.fold-child", in: screen))
      await screen.settleTasks()
      #expect(!showsRowText("Reader", in: screen) && showsRowText("Tester", in: screen))

      var updated = tree
      updated.currentID = "child"
      updated.nodes[1].preview = "Review complete"
      updated.nodes[1].routedModel = "review-model"
      let rootView = try #require(screen.host.subviews.first)
      AgentTreePanel(state: updated, actions: actions).update(rootView, in: .init())
      screen.settle()
      #expect(try button("agents.child-child", in: screen) === explorer)
      #expect(showsRowText("Review complete", in: screen) && !showsRowText("Reader", in: screen))
      try screen.click(button("agents.fold-child", in: screen))
      await screen.settleTasks()
      #expect(showsRowText("Reader", in: screen))

      var failedRefresh = tree
      failedRefresh.errorMessage = "boom"
      let errored = OffscreenWindow(
        AgentTreePanel(state: failedRefresh, actions: AgentTreeActions()).makeView(),
        width: 500, height: 500)
      defer { errored.close() }
      #expect(showsRowText("Couldn't refresh: boom", in: errored) && showsRowText("Explorer", in: errored))
      #expect(try !button("agents.child-child", in: errored).isEnabled)
    }

    @Test("Agent graph swaps from list, opens non-current cards, and clamps zoom with Actual Size reset")
    func graphViewAndZoom() throws {
      let opened = EditedValue([String]())
      let graphTree = AgentTreeState(
        nodes: [
          AgentTreeNode(id: "root", name: "Main", activity: .working, statusLabel: "Working", childCount: 1),
          AgentTreeNode(
            id: "child", parentID: "root", depth: 1, name: "Explorer", activity: .working,
            statusLabel: "Working", preview: "reading files"),
          AgentTreeNode(
            id: "done", parentID: "root", depth: 1, name: "Finished", activity: .done,
            statusLabel: "Done", isSettled: true),
        ],
        currentID: "root")
      let screen = OffscreenWindow(
        AgentTreePanel(state: graphTree, actions: AgentTreeActions(open: { opened.value.append($0) }))
          .makeView(), width: 700, height: 500)
      defer { screen.close() }

      let picker = try #require(screen.controlFrames.first)
      try screen.click(CGPoint(x: picker.maxX - 6, y: picker.midY))
      #expect(screen.list == nil)
      func card(_ id: String) throws -> AgentGraphButton {
        try #require(
          screen.allViews.compactMap { $0 as? AgentGraphButton }.first {
            $0.accessibilityIdentifier() == "agent-graph.\(id)"
          })
      }
      try screen.click(card("child"))
      try screen.click(card("done"))
      try screen.click(card("root"))  // current ignored
      #expect(Set(opened.value) == ["child", "done"] && opened.value.count == 2)

      let scroll = try #require(screen.allViews.lazy.compactMap { $0 as? NSScrollView }.first)
      let width = { scroll.documentView?.frame.width ?? 0 }
      let actual = width()
      try screen.clickControl(at: screen.controlFrames.count - 3)  // zoom in
      #expect(width() > actual)
      try screen.clickControl(at: screen.controlFrames.count - 1)  // actual size
      #expect(width() == actual)
      for _ in 0..<8 { try screen.clickControl(at: screen.controlFrames.count - 2) }  // zoom out
      #expect(width() < actual && width() >= actual * 0.4)

      try screen.click(CGPoint(x: picker.minX + 6, y: picker.midY))
      #expect(screen.list != nil)
    }
  }
#endif
