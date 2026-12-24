import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import Testing

@testable import OmnigentUIComponents
@testable import OmnigentUITestSupport

private typealias Row = OmnigentUIComponents.Row

#if os(macOS)
  import AppKit
  import Observation
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentWorkspaceUI
#endif

@MainActor @Suite("Inspector cross-platform rules")
struct InspectorCrossPlatformRulesTests {
  @Test func defaultsStatusLineAndSections() {
    func state(
      _ status: TurnStatus = .idle, readOnly: Bool = false, failure: String? = nil,
      rows: [OmnigentUIComponents.Row] = [], decisions: [OmnigentUIComponents.DecisionCard] = [],
      sections: [EventSection] = []
    ) -> ConversationViewState {
      ConversationViewState(
        header: SessionHeader(
          id: "s", title: "S", status: status, readOnly: readOnly, failureMessage: failure),
        rows: rows, decisions: decisions, sections: sections)
    }
    let card = PreviewData.subagentCommand
    var other = card
    other.id = "other"
    var answered = state(decisions: [card])
    answered.decisionPhases[card.id] = .answered(summary: "Yes")
    let readyKind = SessionStatusLine(answered).kind
    answered.decisionPhases[card.id] = .failed(message: "No")
    let todos = EventSection(
      id: "todos", title: "Plan", summary: "",
      details: [
        .init(id: "1", title: "Completed: a", text: "Old"),
        .init(id: "2", title: "In progress: b", text: "Writing tests"),
        .init(id: "3", title: "Pending: c", text: "Ship"),
      ])
    let user = Row(id: "u", role: .user, text: "hi")
    let files = [
      EventSection(id: "files-a", title: "", summary: "1 file in repo"),
      EventSection(id: "files-b", title: "", summary: "3 files in other"),
    ]
    let usage = SectionReading.usage(
      EventSection(
        id: "usage", title: "", summary: "",
        details: [
          ("context_tokens", "500"), ("context_window", "1000"), ("total_cost_usd", "1.25"),
          ("usage_by_model", "opus: 1\nsonnet: 2"),
        ].map { DetailSection(id: $0.0, title: "", text: $0.1) }))
    #expect(
      WorkspacePanelDefault.open.showsPanel(isSheet: false)
        && !WorkspacePanelDefault.open.showsPanel(isSheet: true)
        && !WorkspacePanelDefault.collapsed.showsPanel(isSheet: false)
        && SessionStatusLine(state()).kind == .ready && readyKind == .ready
        && SessionStatusLine(state(decisions: [card])).text == "Waiting for you \u{00B7} 1 request"
        && SessionStatusLine(state(readOnly: true, decisions: [card, other])).text
          == "Waiting for a response \u{00B7} 2 requests"
        && SessionStatusLine(answered).kind == .waiting
        && SessionStatusLine(state(.needsResponse)).text == "Waiting for you"
        && SessionStatusLine(state(failure: "Out of memory")).text
          == "Failed \u{00B7} Out of memory"
        && SessionStatusLine(state(.running, sections: [todos])).text
          == "Running \u{00B7} Writing tests"
        && SectionReading.todos(todos).map(\.state) == [.completed, .inProgress, .pending]
        && SessionStatusLine(
          state(rows: [user, Row(id: "a", role: .assistant, text: "hello")], sections: files)
        ).text == "Finished \u{00B7} 4 files changed"
        && SessionStatusLine(
          state(rows: [user, Row(id: "a", role: .assistant, text: "hel", interrupted: true)])
        ).text == "Stopped" && usage.fraction == 0.5 && usage.totalCost == 1.25
        && usage.byModel == ["opus: 1", "sonnet: 2"]
        && SectionReading.Usage(contextTokens: 9, contextWindow: 5, byModel: []).fraction == 1
        && SectionReading.Usage(contextTokens: 5, contextWindow: 0, byModel: []).fraction == nil)
  }

  @Test func taskAndAgentTreeRules() throws {
    let step = TaskRowState(
      id: "build", number: 1, name: "Build", state: .running, stateLabel: "Running",
      action: TaskMenuItem(kind: .stop, title: "Stop"), markerRowID: "build-marker")
    var (native, richRow) = (step, step)
    (native.id, native.isNative, richRow.goal) = ("review", true, "```swift\nprint(1)\n```")
    let expanded: Set<String> = ["build", "review", "missing"]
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
    running.progress.open(step.id)
    running.performRun(.stop)
    state.isStopping = true
    let stoppingRun = source().header.run
    (state.isStopping, state.canStop) = (false, false)
    source().performRun(.resume)
    var updated = step
    updated.menuItem = TaskMenuItem(kind: .retry, title: "Retry")
    let refreshed = InspectorTaskRows([updated], expanded: [], showsWorkflows: false)
    let start = Date(timeIntervalSince1970: 10_000)
    let now = start.addingTimeInterval(90)
    var timed = step
    timed.runningSince = start
    let elapsed = timed.timestamp(at: now)
    timed.endedDate = now
    let nodes = [
      AgentTreeNode(id: "root", name: "Claude Code", childCount: 2),
      AgentTreeNode(id: "a", parentID: "root", depth: 1, name: "a", childCount: 1),
      AgentTreeNode(id: "a1", parentID: "a", depth: 2, name: "a1"),
      AgentTreeNode(id: "b", parentID: "root", depth: 1, name: "b"),
    ]
    let tree = AgentTreeState(nodes: nodes, currentID: "a1")
    var snapshot = AgentTreeState(
      nodes: nodes + [nodes[1]], currentID: "a", errorMessage: "Offline")
    let layout = AgentTreeLayout.layout(nodes)
    let (root, first, second, grandchild) = (
      try #require(layout.centers["root"]), try #require(layout.centers["a"]),
      try #require(layout.centers["b"]), try #require(layout.centers["a1"])
    )
    let errorRows = snapshot.listRows(collapsed: ["a"]).map(\.id)
    (snapshot.nodes, snapshot.errorMessage) = ([nodes[0]], nil)
    #expect(
      InspectorTaskRows([step, native], expanded: expanded, showsWorkflows: true).ids
        == [.header, .task("build"), .history("build"), .task("review"), .workflows]
        && InspectorTaskRows([native, step], expanded: expanded, showsWorkflows: false).ids
          == [.header, .task("review"), .task("build"), .history("build")]
        && InspectorTaskRows([richRow], expanded: [richRow.id], showsWorkflows: false).ids.last
          == .formattedHistory(richRow.id)
        && running.header.showsSave && running.header.saveDisabledReason == "Already saved"
        && stoppingRun == .stopping && commands == ["build", "stop", "continue"]
        && refreshed.task(step.id, offering: .stop) == nil
        && refreshed.task(step.id, offering: .retry) == updated && elapsed == "1m 30s"
        && timed.timestamp(at: now) == TaskTimes.stamp(now, now: now)
        && tree.visible(collapsed: ["a"]).map(\.id) == ["root", "a", "b"]
        && tree.visible(collapsed: ["root"]).map(\.id) == ["root"]
        && errorRows == [.error, .agent("root"), .agent("a"), .agent("b")]
        && root.x == (first.x + second.x) / 2 && grandchild.x == first.x
        && AgentTreeLayout.layout([]).size == .zero
        && snapshot.listRows(collapsed: []).map(\.id) == [.agent("root"), .hint])
  }
}

#if os(macOS)
  @MainActor @Observable private final class WorkspaceHost {
    var tab: InspectorTab = .files
    var maximized = false
    var isPresented = true
    var selectedDocument: String?
    var calls: [String] = []
    var tabBinding: NativeValue<InspectorTab> { .init(get: { self.tab }, set: { self.tab = $0 }) }
    var maxBinding: NativeValue<Bool> {
      .init(get: { self.maximized }, set: { self.maximized = $0 })
    }
    var openBinding: NativeValue<Bool> {
      .init(get: { self.isPresented }, set: { self.isPresented = $0 })
    }
    var documents: InspectorDocuments {
      InspectorDocuments(
        tabs: [
          .init(id: "one", title: "one.swift", detail: "/repo/one.swift", systemImage: "doc"),
          .init(id: "two", title: "two.swift", detail: "/repo/two.swift", systemImage: "doc"),
        ], selected: selectedDocument,
        select: { [self] in (calls, selectedDocument) = (calls + ["select \($0)"], $0) },
        close: { [self] in calls.append("close \($0)") },
        showPanel: { [self] in (calls, selectedDocument) = (calls + ["show panel"], nil) },
        content: contentLabel("viewer of \(selectedDocument ?? "-")", font: .systemFont(ofSize: 14))
      )
    }
  }

  @MainActor @Suite("Inspector workspace, chrome & session info", .serialized)
  struct InspectorWorkspaceAndChromeTests {
    private static let sample = ConversationViewState(
      header: SessionHeader(id: "s", title: "Session", status: .idle))
    private func panelView(
      _ host: WorkspaceHost, state: ConversationViewState = sample,
      slots: @escaping @MainActor (WorkspaceHost) -> WorkspaceSlots = { _ in .filled }
    ) -> NSView {
      let ctx = NativeViewContext()
      return ObservedSlot { slot in
        let panel = WorkspaceInspector(
          state: state, actions: ConversationActions(), slots: slots(host),
          tab: host.tabBinding, maximized: host.maxBinding)
        slot.mount(make: { panel.makeView(in: ctx) }, update: { panel.update($0, in: ctx) })
      }
    }
    private func inspectorButtons(_ screen: OffscreenWindow<NSView>) -> [CGRect] {
      screen.drawnViews.compactMap { view in
        let id = view.accessibilityIdentifier()
        guard view is NSButton, id.hasPrefix("inspector-tab-") || id == "inspector-full-screen"
        else { return nil }
        return view.convert(view.bounds, to: screen.host)
      }.sorted { $0.minX < $1.minX }
    }
    private func clickTab(_ idx: Int, in screen: OffscreenWindow<NSView>) throws {
      let frames = inspectorButtons(screen)
      try #require(frames.indices.contains(idx))
      try screen.click(frames[idx].center)
    }

    @Test func workspaceTabsFallbacksAndDocuments() async throws {
      let (host, noSearch, hiddenHost, linked, docHost) = (
        WorkspaceHost(), WorkspaceHost(), WorkspaceHost(), WorkspaceHost(), WorkspaceHost()
      )
      (noSearch.tab, hiddenHost.tab, hiddenHost.selectedDocument) = (.search, .pullRequests, "one")
      (linked.selectedDocument, docHost.selectedDocument) = ("two", "two")
      try await withSlot(panelView(host), width: 700, height: 500) { screen in
        for (tab, pos) in [(InspectorTab.changes, 1), (.agents, 3), (.search, 5), (.files, 0)] {
          try clickTab(pos, in: screen)
          await screen.settleTasks()
          #expect(host.tab == tab)
          try screen.expectShows("\(tab.rawValue) slot")
        }
        screen.show(panelView(WorkspaceHost(), slots: { _ in WorkspaceSlots() }))
        try screen.expectShows("The session's files appear here when its host is connected.")
        #expect(inspectorButtons(screen).count == 6)
        for (pos, text) in [(1, "No changes"), (4, "Status")] {
          try clickTab(pos, in: screen)
          await screen.settleTasks()
          try screen.expectShows(text)
        }
        screen.show(
          panelView(noSearch) { _ in
            WorkspaceSlots(files: contentLabel("files slot", font: .systemFont(ofSize: 14)))
          })
        try screen.expectShows("files slot", hidden: ["Search"])
        screen.show(
          panelView(hiddenHost) {
            var cfg = WorkspaceSlots.filled
            (cfg.documents, cfg.showsWorkspaceFiles) = ($0.documents, false)
            return cfg
          })
        try screen.expectShows("agents slot", hidden: ["viewer of one"])
        try clickTab(1, in: screen)
        await screen.settleTasks()
        #expect(hiddenHost.tab == .info)
        try screen.expectShows("Status")
        screen.show(
          panelView(linked) {
            var cfg = WorkspaceSlots()
            (cfg.showsWorkspaceFiles, cfg.linkedDocuments) = (false, $0.documents)
            return cfg
          })
        try screen.expectShows("viewer of two", hidden: ["Files"])
        screen.show(
          panelView(docHost) { cur in
            var cfg = WorkspaceSlots.filled
            cfg.documents = cur.documents
            cfg.openNew = {
              [
                .init(
                  id: "open", title: "Heading",
                  items: [
                    .init(id: "terminal", title: "Terminal", systemImage: "terminal") {
                      cur.calls.append("terminal")
                    },
                    .init(
                      id: "browser", title: "Browser", systemImage: "safari",
                      isEnabled: cur.maximized
                    ) { cur.calls.append("browser") },
                  ])
              ]
            }
            return cfg
          })
        try screen.expectShows("viewer of two", hidden: ["files slot"])
        try clickTab(1, in: screen)
        await screen.settleTasks()
        #expect(
          docHost.calls == ["show panel"] && docHost.tab == .changes
            && docHost.selectedDocument == nil)
        for id in ["inspector-document-two", "inspector-close-document-one"] {
          try screen.tabButton(id).performClick(nil)
          await screen.settleTasks()
        }
        try screen.expectShows("viewer of two")
        #expect(docHost.calls == ["show panel", "select two", "close one"])
        let openNew = try screen.view(NSPopUpButton.self, id: "inspector-open-new")
        let menu = try screen.openMenu(openNew)
        #expect(menu.item(named: "Browser")?.isEnabled == false)
        try screen.choose("Terminal", in: menu)
        let fullScreen = try screen.button("inspector-full-screen")
        try screen.click(fullScreen)
        await screen.settleTasks()
        #expect(docHost.maximized && fullScreen.accessibilityLabel() == "Exit full screen")
        let updatedMenu = try screen.openMenu(openNew)
        #expect(updatedMenu.item(named: "Browser")?.isEnabled == true)
        try screen.choose("Browser", in: updatedMenu)
        #expect(docHost.calls.suffix(2) == ["terminal", "browser"])
        let picker = try screen.view(NSPopUpButton.self, id: "inspector-select-panel")
        try screen.choose("/repo/two.swift", in: try screen.openMenu(picker))
        await screen.settleTasks()
        try screen.expectShows("viewer of two")
        try screen.choose("Agents", in: try screen.openMenu(picker))
        await screen.settleTasks()
        #expect(docHost.tab == .agents && docHost.selectedDocument == nil)
      }
    }

    @Test func prRefreshSearchSlotAndTabCounts() async throws {
      let (prHost, searchHost) = (WorkspaceHost(), WorkspaceHost())
      (prHost.tab, searchHost.tab) = (.pullRequests, .search)
      let source = SampleWorkspaceDataSource()
      let model = ContentSearchModel(source: source)
      try await withSlot(
        panelView(
          prHost,
          slots: { host in
            WorkspaceSlots(
              pullRequests: .loaded([], synced: false),
              refreshPullRequests: { host.calls.append("refresh") })
          }), width: 700, height: 500
      ) { screen in
        try await Task.sleep(for: .milliseconds(30))
        screen.settle(0.05)
        #expect(prHost.calls == ["refresh"])
        for custom in [false, true] {
          screen.show(
            panelView(
              searchHost,
              slots: { _ in
                var cfg = WorkspaceSlots.filled
                cfg.setContentSearch(
                  ContentSearchPanel(model: model, source: source, actions: .none, onOpen: { _ in })
                )
                if custom {
                  cfg.search = contentLabel("Custom search", font: .systemFont(ofSize: 14))
                }
                return cfg
              }))
          #expect(screen.views(MacContentSearchView.self).isEmpty == custom)
          if custom { try screen.expectShows("Custom search") }
        }
      }
      var counted = Self.sample
      counted.sections = [
        EventSection(
          id: "files-1", title: "Files", summary: "",
          details: [
            .init(id: "a", title: "a.swift", text: "M"),
            .init(id: "b", title: "b.swift", text: "A"),
          ]),
        PreviewData.childSection("1", title: "One", state: .working),
        PreviewData.childSection("2", title: "Two", state: .done),
      ]
      counted.pullRequests = [
        PullRequestSummary(
          id: "1", number: 1, title: "T", repo: "r", url: "https://example.test/1", status: .open)
      ]
      let labels = InspectorTabLabels(state: counted, slots: WorkspaceSlots())
      var withTasks = WorkspaceSlots()
      withTasks.tasks = TasksSlot { TasksPanelContent(state: .empty) }
      let shownIndex = InspectorTab.shown(withTasks).firstIndex(of: .tasks)
      withTasks.tasks?.isShown = { false }
      #expect(
        labels.label(for: .changes) == "Changes (2)" && labels.label(for: .agents) == "Agents (1/2)"
          && labels.label(for: .pullRequests) == "Pull Requests (1)" && shownIndex == 3
          && !InspectorTab.shown(withTasks).contains(.tasks))
    }

    @Test func presentationRelayAndShortcuts() async throws {
      func makePresentation(
        _ host: WorkspaceHost, active: Bool = true, slots: WorkspaceSlots = .filled
      ) -> (WorkspaceInspectorPresentation, NSView) {
        let presentation = WorkspaceInspectorPresentation(
          state: ConversationViewState(header: .init(id: "s", title: "Session")),
          actions: ConversationActions(), slots: slots, isPresented: host.openBinding,
          tab: host.tabBinding, preferredWidth: .local(nil))
        return (
          presentation,
          presentation.makeView(
            content: NSTextField(labelWithString: "conversation"),
            in: NativeViewContext().setting(\.isActiveTabPane, active))
        )
      }
      func isCollapsed(_ screen: OffscreenWindow<NSView>) -> Bool {
        (screen.views(NSSplitView.self).first?.delegate as? NSSplitViewController)?
          .splitViewItems.last?.isCollapsed ?? false
      }
      let (first, second, shortcutHost, inactiveHost) = (
        WorkspaceHost(), WorkspaceHost(), WorkspaceHost(), WorkspaceHost()
      )
      (second.isPresented, shortcutHost.isPresented, shortcutHost.selectedDocument) = (
        false, false, "one"
      )
      inactiveHost.isPresented = false
      var docSlots = WorkspaceSlots.filled
      docSlots.documents = shortcutHost.documents
      let (_, root) = makePresentation(first)
      try await withSlot(root, width: 1_000, height: 600) { screen in
        try screen.expectShows("conversation", "files slot")
        #expect(!isCollapsed(screen))
        makePresentation(second).0.update(root, in: .init())
        await screen.settleTasks()
        #expect(isCollapsed(screen) && first.isPresented)
        second.isPresented = true
        await screen.settleTasks()
        #expect(!isCollapsed(screen))
        screen.show(makePresentation(shortcutHost, slots: docSlots).1)
        try screen.press(keyCode: 3, characters: "f", modifiers: [.command, .shift])
        #expect(
          shortcutHost.tab == .search && shortcutHost.isPresented
            && shortcutHost.calls == ["show panel"])
        try screen.press(keyCode: 19, characters: "2", modifiers: [.command, .option])
        #expect(shortcutHost.tab == .changes)
        screen.show(makePresentation(inactiveHost, active: false).1)
        try screen.press(keyCode: 3, characters: "f", modifiers: [.command, .shift])
        try screen.press(keyCode: 19, characters: "2", modifiers: [.command, .option])
        #expect(!inactiveHost.isPresented && inactiveHost.tab == .files)
      }
      let relay = InspectorColumnRelay()
      var (writes, states) = ((0, 0), (true, false))
      let firstBinding = NativeValue(
        get: { states.0 },
        set: {
          writes.0 += 1
          states.0 = $0
        })
      let nextBinding = NativeValue(
        get: { states.1 },
        set: {
          writes.1 += 1
          states.1 = $0
        })
      relay.hand(firstBinding)
      relay.isPresented = false
      let firstDone = !states.0 && writes.0 == 1
      states.0 = true
      relay.hand(firstBinding)
      relay.hand(nextBinding)
      relay.isPresented = true
      let (watcher, exits) = (FullScreenEscapeWatcher.WatcherView(), EditedValue(0))
      watcher.exit = { exits.value += 1 }
      let esc = FullScreenEscapeWatcher.WatcherView.escapeKeyCode
      let inactiveEsc = watcher.handle(keyCode: esc, modifiers: [], responder: nil)
      watcher.isActive = true
      let editor = NSTextView()
      let editableEsc = watcher.handle(keyCode: esc, modifiers: [], responder: editor)
      editor.isEditable = false
      #expect(
        firstDone && !states.1 && writes.1 == 0 && !inactiveEsc && !editableEsc
          && watcher.handle(keyCode: esc, modifiers: [], responder: editor)
          && !watcher.handle(keyCode: esc, modifiers: .command, responder: nil) && exits.value == 1)
    }

    @Test func sessionInspectorAndPlanAccordion() throws {
      let emptyState = ConversationViewState(header: SessionHeader(id: "sess-1", title: "S"))
      let opened = ActionLog()
      var actions = ConversationActions()
      actions.openSession = { opened.record($0) }
      let fullState = ConversationViewState(
        header: SessionHeader(
          id: "sess-1", title: "S", failureMessage: "Out of memory",
          settings: SessionSettings(
            harness: "claude", baseModel: "opus", reasoningEffort: .value(value: "high"),
            hostOnline: true, runnerOnline: false, routingMode: "fast")),
        rows: [
          Row(
            id: "b", role: .tool,
            activity: Activity(
              kind: .clientTask, title: "Stopped", status: "completed",
              details: [.init(id: "d", title: "Log", text: "Task finished")]),
            isActivityOnly: true)
        ],
        sections: [
          EventSection(
            id: "files-a", title: "Files", summary: "2 files in repo",
            details: [
              .init(id: "1", title: "src/new.swift", text: "added"),
              .init(id: "2", title: "src/edit.swift", text: "modified"),
            ]),
          EventSection(id: "child-a", title: "Tester", summary: "Running", sessionId: "child-1"),
          EventSection(
            id: "usage", title: "Usage", summary: "",
            details: [
              ("context_tokens", "500"), ("context_window", "1000"), ("total_cost_usd", "1.5"),
            ].map { DetailSection(id: $0.0, title: "", text: $0.1) }),
          EventSection(
            id: "details", title: "Detailed", summary: "More",
            details: [.init(id: "d", title: "Inner", text: "Inner text")]),
        ])
      let plan = EventSection(
        id: "todos", title: "Plan", summary: "",
        details: [
          .init(id: "1", title: "Completed: first", text: "Read the code"),
          .init(id: "2", title: "In progress: second", text: "Write the test"),
          .init(id: "3", title: "Pending: third", text: "Ship it"),
        ])
      var emptyPlan = plan
      emptyPlan.details = []
      try withSlot(
        SessionInspectorView(state: emptyState, actions: ConversationActions()).makeView(),
        width: 500, height: 1_100
      ) { screen in
        try screen.expectShows("sess-1", hidden: ["Harness", "Usage"])
        try screen.click(try screen.first(MacToolCopyButton.self))
        #expect(copiedText() == "sess-1")
        screen.show(SessionInspectorView(state: fullState, actions: actions).makeView())
        try screen.expectShows(
          "opus", "High", "Fast", "Out of memory", "500 of 1,000 context tokens", "$1.50",
          hidden: ["Inner text"])
        try screen.clickButton(id: "inspector-section-child-a")
        #expect(opened.take() == ["child-1"])
        let other = try #require(
          screen.views(MacInspectorResourceCell.self).map(\.button).first {
            $0.accessibilityLabel() == "Detailed, More"
          })
        try screen.click(other)
        screen.settle(0.1)
        try screen.expectShows("Inner text")
        for id in ["inspector-lifecycle", "activity-toggle-b"] {
          try screen.clickButton(id: id)
          screen.settle(0.1)
        }
        try screen.expectShows("Task finished")
        screen.show(
          AgentsPanel(
            state: ConversationViewState(
              header: SessionHeader(
                id: "s", title: "S", settings: SessionSettings(parentId: "parent")))
          ) { opened.record($0) }.makeView())
        try screen.expectShows("Parent session")
        try screen.clickLastControl()
        #expect(opened.take() == ["parent"])
        screen.show(PlanAccordion(section: plan).makeView())
        try screen.expectShows("Plan \u{00B7} 1 of 3 done", "Write the test", hidden: ["Ship it"])
        try screen.clickControl(at: 0)
        try screen.expectShows("Read the code", "Ship it")
        try screen.clickControl(at: 0)
        screen.settle(0.3)
        try screen.expectShows(hidden: ["Ship it"])
        screen.show(PlanAccordion(section: emptyPlan).makeView())
        try screen.expectShows("Plan \u{00B7} 0 of 0 done")
      }
    }
  }

  @MainActor @Suite("Inspector Tasks & Agents panels", .serialized)
  struct InspectorTasksAndAgentsPanelTests {
    private static let started = Date(timeIntervalSince1970: 1_795_080_500)
    private static let plan = TaskListState(
      planName: "Ship the JSON flag", updatedAt: started, summary: "2 of 4 finished",
      counts: [.init(state: .running, text: "1 running"), .init(state: .failed, text: "1 failed")],
      canStop: true, fromPlan: true,
      rows: [
        .init(
          id: "build", number: 1, name: "Build", state: .done, stateLabel: "Done",
          detail: .text("Compiled"), endedAt: started, markerRowID: "row_build"),
        .init(
          id: "test", number: 2, name: "Run the tests", state: .running, stateLabel: "Running",
          detail: .text("Running the suite"), runningSince: started,
          action: TaskMenuItem(kind: .stop, title: "Stop")),
        .init(
          id: "docs", number: 3, name: "Update the docs", state: .failed, stateLabel: "Failed",
          detail: .text("Lint broke"), action: TaskMenuItem(kind: .retry, title: "Retry")),
        .init(
          id: "ship", number: 4, name: "Ship it", state: .waiting, stateLabel: "Not started",
          detail: .cantStart(failed: "Update the docs"),
          dependsOn: ["Run the tests", "Update the docs"]),
      ])

    @Test func tasksPanelHeaderAndWorkflowStrip() async throws {
      let (log, oldLog, curLog) = (ActionLog(), ActionLog(), ActionLog())
      var (stopping, plan) = (Self.plan, Self.plan)
      (stopping.canStop, stopping.isStopping) = (false, true)
      let manyRows = (1...50).map {
        TaskRowState(
          id: "step-\($0)", number: $0, name: "Check \($0)", state: .ready, stateLabel: "Ready")
      }
      let slot = LiveSlot((TasksPanelState.loaded(Self.plan), Optional("docs"))) { pair, _ in
        TasksPanel(
          content: TasksPanelContent(
            state: pair.0, taskToShow: pair.1, perform: { log.record("\($0.rawValue) \($1.id)") },
            stop: log.tap("stop"), continuePlan: log.tap("continue"), showInChat: log.tap("chat"),
            retry: log.tap("retry"), shown: log.tap("shown"))
        ).makeView()
      }
      try await withWindow(slot, width: 420, height: 640) { screen in
        await screen.settleTasks()
        #expect(log.entries.contains("shown"))
        try screen.expectShows("Ship the JSON flag", "Run the tests", "Update the docs failed")
        for id in ["tasks-plan-stop", "tasks-row-show-build"] { try screen.clickButton(id: id) }
        #expect(log.entries.suffix(2) == ["stop", "chat row_build"])
        slot.show((.loaded(stopping), nil), on: screen)
        try screen.expectShows("Stopping\u{2026}")
        slot.show((.failed("Gone."), nil), on: screen)
        try screen.expectShows("Gone.")
        try screen.clickControl(at: 0)
        #expect(log.entries.last == "retry")
        slot.show((.empty, nil), on: screen)
        try screen.expectShows("No tasks yet")
        slot.show(
          (.loaded(TaskListState(summary: "Progress", fromPlan: true, rows: manyRows)), nil),
          on: screen)
        let strip = try screen.first(MacTaskProgressView.self)
        #expect(screen.window.makeFirstResponder(strip.buttons[44]) == true)
        try screen.press(keyCode: 49, characters: " ")
        await screen.settleTasks()
        let table = try screen.first(NSTableView.self)
        #expect(NSLocationInRange(45, table.rows(in: table.visibleRect)))
      }
      func listSource(_ target: ActionLog, reason: String? = nil) -> InspectorTaskList {
        var content = TasksPanelContent(
          state: .loaded(plan), stop: target.tap("stop"), continuePlan: target.tap("continue"))
        content.graph = WorkflowGraphState(steps: [], edges: [], rows: 0, columns: 0)
        content.saveAsWorkflow = WorkflowSaveSource(
          initialName: plan.planName ?? "", disabledReason: reason, save: { _ in })
        return InspectorTaskList(
          list: plan, content: content,
          rows: InspectorTaskRows(plan.rows, expanded: [], showsWorkflows: false), jump: nil,
          expanded: [], select: { target.record($0) }, toggle: { _ in },
          openGraph: target.tap("graph"), saveWorkflow: target.tap("save"))
      }
      let cell = MacTaskHeaderCell()
      cell.show(listSource(oldLog, reason: "Already saved"), environment: .init(), width: 420)
      func cellBtn(_ id: String) throws -> NSButton {
        try #require(cell.subviews.first { $0.accessibilityIdentifier() == id } as? NSButton)
      }
      let (button, graph) = (try cellBtn("tasks-plan-stop"), try cellBtn("tasks-plan-graph"))
      let menu = try #require(
        (cell.subviews.first { $0.accessibilityIdentifier() == "tasks-plan-menu" } as? NSPopUpButton)?
          .menu)
      let disabledBefore = menu.items.last?.isEnabled == false
      cell.show(listSource(curLog, reason: "Already saved"), environment: .init(), width: 420)
      let pressedGraph = graph.accessibilityPerformPress()
      (plan.canStop, plan.canContinue) = (false, true)
      cell.show(listSource(curLog), environment: .init(), width: 420)
      let enabledAndContinue =
        menu.items.last?.isEnabled == true && button.accessibilityPerformPress()
      menu.performActionForItem(at: 1)
      #expect(
        disabledBefore && pressedGraph && enabledAndContinue && oldLog.entries.isEmpty
          && curLog.entries == ["graph", "continue", "save"])
      var run = WorkflowRunRowState(
        id: "run", sessionID: "first", title: "Release", startedAt: .now, glyph: .running,
        stateLabel: "Running")
      run.steps = [
        .init(id: "build", number: 1, name: "Build"), .init(id: "test", number: 2, name: "Test"),
      ]
      run.steps[0].action = TaskMenuItem(kind: .stop, title: "Stop")
      var (calls, actions): ([String], WorkflowDetailActions) = ([], WorkflowDetailActions())
      (actions.openTask, actions.taskAction) = (
        { calls.append("\($0) \($1)") }, { calls.append("\($0) \($1) \($2.rawValue)") }
      )
      let host = WorkflowRunStrip(run: run, actions: actions).makeView()
      try withWindow(host, width: 240, height: 80) { screen in
        let strip = try screen.first(MacTaskProgressView.self)
        let btn = strip.buttons[0]
        try screen.click(btn)
        let stale = try #require(btn.menu(for: NSEvent()))
        run.steps.reverse()
        (run.id, run.sessionID) = ("replacement", "second")
        run.steps[1].action = TaskMenuItem(kind: .retry, title: "Retry")
        WorkflowRunStrip(run: run, actions: actions).update(host, in: .init())
        screen.settle()
        #expect(strip.buttons[1] === btn && btn.accessibilityPerformPress() == true)
        stale.performActionForItem(at: 0)
        try #require(btn.menu(for: NSEvent())).performActionForItem(at: 0)
        #expect(calls == ["first build", "second build", "second build retry"])
      }
    }

    @Test func agentTreeAndGraph() async throws {
      let tree = AgentTreeState(
        nodes: [
          .init(
            id: "root", name: "Main", activity: .working, statusLabel: "Working", childCount: 2),
          .init(
            id: "child", parentID: "root", depth: 1, name: "Explorer", role: .explore,
            activity: .working, statusLabel: "Working", preview: "reading files", childCount: 1),
          .init(
            id: "grandchild", parentID: "child", depth: 2, name: "Reader", role: .docs,
            activity: .needsYou, statusLabel: "Needs you"),
          .init(
            id: "settled", parentID: "root", depth: 1, name: "Tester", role: .test,
            activity: .failed, statusLabel: "Failed", statusDetail: "tunnel closed",
            isSettled: true, routedModel: "fast-model"),
        ], currentID: "settled")
      func showsRow(_ text: String, in screen: OffscreenWindow<NSView>) -> Bool {
        screen.views(NSTextField.self).contains {
          !$0.isHiddenOrHasHiddenAncestor && $0.stringValue == text
        }
      }
      var erroredTree = tree
      erroredTree.errorMessage = "boom"
      let graphTree = AgentTreeState(
        nodes: [
          .init(
            id: "root", name: "Main", activity: .working, statusLabel: "Working", childCount: 1),
          .init(
            id: "child", parentID: "root", depth: 1, name: "Explorer", activity: .working,
            statusLabel: "Working", preview: "reading files"),
          .init(
            id: "done", parentID: "root", depth: 1, name: "Finished", activity: .done,
            statusLabel: "Done", isSettled: true),
        ], currentID: "root")
      let (opened, refreshes) = (ActionLog(), EditedValue(0))
      let actions = AgentTreeActions(
        open: { opened.record($0) }, refresh: { refreshes.value += 1 })
      let panel = AgentTreePanel(state: tree, actions: actions).makeView()
      try await withSlot(panel, width: 700, height: 500) { screen in
        for id in ["agents.child-child", "agents.main", "agents.child-settled"] {
          try screen.clickButton(id: id, visibleOnly: true)
        }
        try screen.clickControl(at: 0)
        #expect(opened.take() == ["child", "root"] && refreshes.value == 1)
        let explorer = try screen.button("agents.child-child", visibleOnly: true)
        try screen.clickButton(id: "agents.fold-child", visibleOnly: true)
        await screen.settleTasks()
        #expect(!showsRow("Reader", in: screen) && showsRow("Tester", in: screen))
        var updated = tree
        (updated.currentID, updated.nodes[1].preview, updated.nodes[1].routedModel) = (
          "child", "Review complete", "review-model"
        )
        AgentTreePanel(state: updated, actions: actions).update(panel, in: .init())
        screen.settle()
        let sameExplorer = try screen.button("agents.child-child", visibleOnly: true)
        #expect(
          sameExplorer === explorer && showsRow("Review complete", in: screen)
            && !showsRow("Reader", in: screen))
        try screen.clickButton(id: "agents.fold-child", visibleOnly: true)
        await screen.settleTasks()
        #expect(showsRow("Reader", in: screen))
        screen.show(AgentTreePanel(state: erroredTree, actions: AgentTreeActions()).makeView())
        let childEnabled = try screen.button("agents.child-child", visibleOnly: true).isEnabled
        #expect(
          showsRow("Couldn't refresh: boom", in: screen) && showsRow("Explorer", in: screen)
            && !childEnabled)
        screen.show(
          AgentTreePanel(state: graphTree, actions: AgentTreeActions(open: { opened.record($0) }))
            .makeView())
        let picker = try #require(screen.controlFrames.first)
        try screen.click(CGPoint(x: picker.maxX - 6, y: picker.midY))
        #expect(screen.list == nil)
        for id in ["child", "done", "root"] {
          try screen.click(try screen.view(AgentGraphButton.self, id: "agent-graph.\(id)"))
        }
        let hits = opened.take()
        #expect(Set(hits) == ["child", "done"] && hits.count == 2)
        let scroll = try screen.first(NSScrollView.self)
        let width = { scroll.documentView?.frame.width ?? 0 }
        let actual = width()
        try screen.clickControl(at: screen.controlFrames.count - 3)
        #expect(width() > actual)
        try screen.clickLastControl()
        #expect(width() == actual)
        for _ in 0..<8 { try screen.clickControl(at: screen.controlFrames.count - 2) }
        #expect(width() < actual && width() >= actual * 0.4)
        try screen.click(CGPoint(x: picker.minX + 6, y: picker.midY))
        #expect(screen.list != nil)
      }
    }
  }
#endif
