import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import Testing

@testable import OmnigentUIComponents
@testable import OmnigentUITestSupport

private typealias Row = OmnigentUIComponents.Row
private typealias ConvSt = ConversationViewState
private typealias SessHdr = SessionHeader
private typealias SecRead = SectionReading
private typealias TaskSt = TaskListState
private typealias TaskRow = TaskRowState
private typealias ATNode = AgentTreeNode
private typealias ATState = AgentTreeState
private typealias ATLayout = AgentTreeLayout

#if os(macOS)
  import AppKit
  import Observation
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentWorkspaceUI
#endif

private func evtSec(
  _ id: String, _ title: String = "", _ sum: String = "", _ rows: (String, String, String)...
) -> EventSection {
  EventSection(
    id: id, title: title, summary: sum,
    details: rows.map { DetailSection(id: $0.0, title: $0.1, text: $0.2) })
}

@MainActor @Suite("Inspector cross-platform rules")
struct InspectorCrossPlatformRulesTests {
  @Test func defaultsStatusLineAndSections() {
    func state(
      _ status: TurnStatus = .idle, readOnly: Bool = false, fail: String? = nil, rows: [Row] = [],
      decs: [OmnigentUIComponents.DecisionCard] = []
    ) -> ConvSt {
      ConvSt(
        header: SessHdr(
          id: "s", title: "S", status: status, readOnly: readOnly, failureMessage: fail),
        rows: rows, decisions: decs)
    }
    func line(_ conv: ConvSt) -> SessionStatusLine { SessionStatusLine(conv) }
    let card = PreviewData.subagentCommand
    var (other, answered) = (card, state(decs: [card]))
    (other.id, answered.decisionPhases[card.id]) = ("other", .answered(summary: "Yes"))
    let readyKind = line(answered).kind
    answered.decisionPhases[card.id] = .failed(message: "No")
    let todos = evtSec(
      "todos", "Plan", "", ("1", "Completed: a", "Old"), ("2", "In progress: b", "Writing tests"),
      ("3", "Pending: c", "Ship"))
    let user = Row(id: "u", role: .user, text: "hi")
    let files = [
      evtSec("files-a", "", "1 file in repo"), evtSec("files-b", "", "3 files in other"),
    ]
    let usage = SecRead.usage(
      evtSec(
        "usage", "", "", ("context_tokens", "", "500"), ("context_window", "", "1000"),
        ("total_cost_usd", "", "1.25"), ("usage_by_model", "", "opus: 1\nsonnet: 2")))
    var (runSt, doneSt) = (
      state(.running), state(rows: [user, Row(id: "a", role: .assistant, text: "hello")])
    )
    (runSt.sections, doneSt.sections) = ([todos], files)
    #expect(
      WorkspacePanelDefault.open.showsPanel(isSheet: false)
        && !WorkspacePanelDefault.open.showsPanel(isSheet: true)
        && !WorkspacePanelDefault.collapsed.showsPanel(isSheet: false)
        && line(state()).kind == .ready && readyKind == .ready
        && line(state(decs: [card])).text == "Waiting for you \u{00B7} 1 request"
        && line(state(readOnly: true, decs: [card, other])).text
          == "Waiting for a response \u{00B7} 2 requests"
        && line(answered).kind == .waiting && line(state(.needsResponse)).text == "Waiting for you"
        && line(state(fail: "Out of memory")).text == "Failed \u{00B7} Out of memory"
        && line(runSt).text == "Running \u{00B7} Writing tests"
        && SecRead.todos(todos).map(\.state) == [.completed, .inProgress, .pending]
        && line(doneSt).text == "Finished \u{00B7} 4 files changed"
        && line(
          state(rows: [user, Row(id: "a", role: .assistant, text: "hel", interrupted: true)])
        ).text == "Stopped" && usage.fraction == 0.5 && usage.totalCost == 1.25
        && usage.byModel == ["opus: 1", "sonnet: 2"]
        && SecRead.Usage(contextTokens: 9, contextWindow: 5, byModel: []).fraction == 1
        && SecRead.Usage(contextTokens: 5, contextWindow: 0, byModel: []).fraction == nil)
  }

  @Test func taskAndAgentTreeRules() throws {
    let step = TaskRow(
      id: "build", number: 1, name: "Build", state: .running, stateLabel: "Running",
      action: TaskMenuItem(kind: .stop, title: "Stop"), markerRowID: "build-marker")
    var (native, rich, updated, timed) = (step, step, step, step)
    (native.id, native.isNative, rich.goal, updated.menuItem) = (
      "review", true, "```swift\nprint(1)\n```", TaskMenuItem(kind: .retry, title: "Retry")
    )
    let exp: Set<String> = ["build", "review", "missing"]
    var cmds: [String] = []
    var state = TaskSt(
      planName: "Build", summary: "In progress",
      counts: [.init(state: .running, text: "1 running")], paused: "Paused", canStop: true,
      canContinue: true, rows: [step])
    var content = TasksPanelContent(
      state: .loaded(state), stop: { cmds.append("stop") },
      continuePlan: { cmds.append("continue") })
    content.saveAsWorkflow = WorkflowSaveSource(
      initialName: "Build", disabledReason: "Already saved"
    ) { _ in }
    func rows(_ items: [TaskRow], _ expanded: Set<String> = [], showsWF: Bool = false)
      -> InspectorTaskRows
    { InspectorTaskRows(items, expanded: expanded, showsWorkflows: showsWF) }
    func src() -> InspectorTaskList {
      InspectorTaskList(
        list: state, content: content, rows: rows(state.rows), jump: nil, expanded: [],
        select: { cmds.append($0) }, toggle: { _ in })
    }
    let running = src()
    running.progress.open(step.id)
    running.performRun(.stop)
    state.isStopping = true
    let stoppingRun = src().header.run
    (state.isStopping, state.canStop) = (false, false)
    src().performRun(.resume)
    let (refreshed, start, now) = (
      rows([updated]), Date(timeIntervalSince1970: 10_000), Date(timeIntervalSince1970: 10_090)
    )
    timed.runningSince = start
    let elapsed = timed.timestamp(at: now)
    timed.endedDate = now
    let nodes = [
      ATNode(id: "root", name: "Claude Code", childCount: 2),
      ATNode(id: "a", parentID: "root", depth: 1, name: "a", childCount: 1),
      ATNode(id: "a1", parentID: "a", depth: 2, name: "a1"),
      ATNode(id: "b", parentID: "root", depth: 1, name: "b"),
    ]
    let (tree, layout) = (ATState(nodes: nodes, currentID: "a1"), ATLayout.layout(nodes))
    var snap = ATState(nodes: nodes + [nodes[1]], currentID: "a", errorMessage: "Offline")
    let (root, first, second, grand) = (
      try #require(layout.centers["root"]), try #require(layout.centers["a"]),
      try #require(layout.centers["b"]), try #require(layout.centers["a1"])
    )
    let errRows = snap.listRows(collapsed: ["a"]).map(\.id)
    (snap.nodes, snap.errorMessage) = ([nodes[0]], nil)
    #expect(
      rows([step, native], exp, showsWF: true).ids == [
        .header, .task("build"), .history("build"), .task("review"), .workflows,
      ]
        && rows([native, step], exp).ids == [
          .header, .task("review"), .task("build"), .history("build"),
        ] && rows([rich], [rich.id]).ids.last == .formattedHistory(rich.id)
        && running.header.showsSave && running.header.saveDisabledReason == "Already saved"
        && stoppingRun == .stopping && cmds == ["build", "stop", "continue"]
        && refreshed.task(step.id, offering: .stop) == nil
        && refreshed.task(step.id, offering: .retry) == updated && elapsed == "1m 30s"
        && timed.timestamp(at: now) == TaskTimes.stamp(now, now: now)
        && tree.visible(collapsed: ["a"]).map(\.id) == ["root", "a", "b"]
        && tree.visible(collapsed: ["root"]).map(\.id) == ["root"]
        && errRows == [.error, .agent("root"), .agent("a"), .agent("b")]
        && root.x == (first.x + second.x) / 2 && grand.x == first.x
        && ATLayout.layout([]).size == .zero
        && snap.listRows(collapsed: []).map(\.id) == [.agent("root"), .hint])
  }
}

#if os(macOS)
  @MainActor @Observable private final class WorkspaceHost {
    var tab: InspectorTab = .files
    var maximized = false
    var isPresented = true
    var selectedDocument: String?
    var calls: [String] = []
    func bind<Value>(_ path: ReferenceWritableKeyPath<WorkspaceHost, Value>) -> NativeValue<Value> {
      .init(get: { self[keyPath: path] }, set: { self[keyPath: path] = $0 })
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
    private static let sample = ConvSt(header: SessHdr(id: "s", title: "Session", status: .idle))
    private func panelView(
      _ host: WorkspaceHost, state: ConvSt = sample,
      slots: @escaping @MainActor (WorkspaceHost) -> WorkspaceSlots = { _ in .filled }
    ) -> NSView {
      let ctx = NativeViewContext()
      return ObservedSlot { slot in
        let panel = WorkspaceInspector(
          state: state, actions: ConversationActions(), slots: slots(host), tab: host.bind(\.tab),
          maximized: host.bind(\.maximized))
        slot.mount(make: { panel.makeView(in: ctx) }, update: { panel.update($0, in: ctx) })
      }
    }
    private func inspBtns(_ win: Win) -> [CGRect] {
      win.drawnViews.compactMap { view in
        let id = view.accessibilityIdentifier()
        guard view is NSButton, id.hasPrefix("inspector-tab-") || id == "inspector-full-screen"
        else { return nil }
        return view.convert(view.bounds, to: win.host)
      }.sorted { $0.minX < $1.minX }
    }
    private func iTab(_ idx: Int) -> UIStep {
      .act { win in
        let frames = inspBtns(win)
        try #require(frames.indices.contains(idx))
        try win.click(frames[idx].center)
        await win.settleTasks()
      }
    }
    private func cfgSlots(_ base: WorkspaceSlots = .filled, _ edit: (inout WorkspaceSlots) -> Void)
      -> WorkspaceSlots
    {
      var cfg = base
      edit(&cfg)
      return cfg
    }

    @Test func workspaceTabsFallbacksAndDocuments() async throws {
      let (host, noSearch, hidden, linked, docHost) = (
        WorkspaceHost(), WorkspaceHost(), WorkspaceHost(), WorkspaceHost(), WorkspaceHost()
      )
      (
        noSearch.tab, hidden.tab, hidden.selectedDocument, linked.selectedDocument,
        docHost.selectedDocument
      ) = (.search, .pullRequests, "one", "two", "two")
      let noSearchView = panelView(noSearch) { _ in
        WorkspaceSlots(files: contentLabel("files slot", font: .systemFont(ofSize: 14)))
      }
      let hidView = panelView(hidden) { cur in
        cfgSlots { ($0.documents, $0.showsWorkspaceFiles) = (cur.documents, false) }
      }
      let linkView = panelView(linked) { cur in
        cfgSlots(WorkspaceSlots()) {
          ($0.showsWorkspaceFiles, $0.linkedDocuments) = (false, cur.documents)
        }
      }
      let docView = panelView(docHost) { cur in
        cfgSlots {
          $0.documents = cur.documents
          $0.openNew = {
            [
              .init(
                id: "open", title: "Heading",
                items: [
                  .init(id: "terminal", title: "Terminal", systemImage: "terminal") {
                    cur.calls.append("terminal")
                  },
                  .init(
                    id: "browser", title: "Browser", systemImage: "safari", isEnabled: cur.maximized
                  ) { cur.calls.append("browser") },
                ])
            ]
          }
        }
      }
      try await withSlot(panelView(host), width: 700, height: 500) { win in
        for (tab, pos) in [(InspectorTab.changes, 1), (.agents, 3), (.search, 5), (.files, 0)] {
          try await win.drive(iTab(pos), .exp(host.tab == tab), .has("\(tab.rawValue) slot"))
        }
        try await win.drive(
          .show(panelView(WorkspaceHost()) { _ in WorkspaceSlots() }),
          .has("The session's files appear here when its host is connected."),
          .exp(inspBtns(win).count == 6), iTab(1), .has("No changes"), iTab(4), .has("Status"),
          .show(noSearchView), .see(["files slot"], hidden: ["Search"]), .show(hidView),
          .see(["agents slot"], hidden: ["viewer of one"]), iTab(1), .exp(hidden.tab == .info),
          .has("Status"), .show(linkView), .see(["viewer of two"], hidden: ["Files"]),
          .show(docView), .see(["viewer of two"], hidden: ["files slot"]), iTab(1),
          .exp(
            docHost.calls == ["show panel"] && docHost.tab == .changes
              && docHost.selectedDocument == nil),
          .act { try $0.tabButton("inspector-document-two").performClick(nil) }, .wait,
          .act { try $0.tabButton("inspector-close-document-one").performClick(nil) }, .wait,
          .has("viewer of two"), .exp(docHost.calls == ["show panel", "select two", "close one"]))
        let (openNew, fullBtn, picker) = (
          try win.view(NSPopUpButton.self, id: "inspector-open-new"),
          try win.button("inspector-full-screen"),
          try win.view(NSPopUpButton.self, id: "inspector-select-panel")
        )
        let menu = try win.openMenu(openNew)
        try await win.drive(
          .exp(menu.item(named: "Browser")?.isEnabled == false),
          .act { try $0.choose("Terminal", in: menu) }, .act { try $0.click(fullBtn) }, .wait,
          .exp(docHost.maximized && fullBtn.accessibilityLabel() == "Exit full screen"),
          .act {
            let upMenu = try $0.openMenu(openNew)
            #expect(upMenu.item(named: "Browser")?.isEnabled == true)
            try $0.choose("Browser", in: upMenu)
          }, .exp(docHost.calls.suffix(2) == ["terminal", "browser"]),
          .act { try $0.choose("/repo/two.swift", in: try $0.openMenu(picker)) }, .wait,
          .has("viewer of two"), .act { try $0.choose("Agents", in: try $0.openMenu(picker)) },
          .wait, .exp(docHost.tab == .agents && docHost.selectedDocument == nil))
      }
    }

    @Test func prRefreshSearchSlotAndTabCounts() async throws {
      let (prHost, searchHost, source) = (
        WorkspaceHost(), WorkspaceHost(), SampleWorkspaceDataSource()
      )
      (prHost.tab, searchHost.tab) = (.pullRequests, .search)
      let model = ContentSearchModel(source: source)
      let prPanel = panelView(prHost) { host in
        WorkspaceSlots(
          pullRequests: .loaded([], synced: false),
          refreshPullRequests: { host.calls.append("refresh") })
      }
      try await withSlot(prPanel, width: 700, height: 500) { win in
        try await Task.sleep(for: .milliseconds(30))
        win.settle(0.05)
        #expect(prHost.calls == ["refresh"])
        for custom in [false, true] {
          win.show(
            panelView(searchHost) { _ in
              cfgSlots {
                $0.setContentSearch(
                  ContentSearchPanel(model: model, source: source, actions: .none, onOpen: { _ in })
                )
                if custom {
                  $0.search = contentLabel("Custom search", font: .systemFont(ofSize: 14))
                }
              }
            })
          #expect(win.views(MacContentSearchView.self).isEmpty == custom)
          if custom { try win.expectShows("Custom search") }
        }
      }
      var (counted, withTasks) = (Self.sample, WorkspaceSlots())
      counted.sections = [
        evtSec("files-1", "Files", "", ("a", "a.swift", "M"), ("b", "b.swift", "A")),
        PreviewData.childSection("1", title: "One", state: .working),
        PreviewData.childSection("2", title: "Two", state: .done),
      ]
      counted.pullRequests = [
        .init(
          id: "1", number: 1, title: "T", repo: "r", url: "https://example.test/1", status: .open)
      ]
      withTasks.tasks = TasksSlot { TasksPanelContent(state: .empty) }
      let (labels, shownIdx) = (
        InspectorTabLabels(state: counted, slots: WorkspaceSlots()),
        InspectorTab.shown(withTasks).firstIndex(of: .tasks)
      )
      withTasks.tasks?.isShown = { false }
      #expect(
        labels.label(for: .changes) == "Changes (2)" && labels.label(for: .agents) == "Agents (1/2)"
          && labels.label(for: .pullRequests) == "Pull Requests (1)" && shownIdx == 3
          && !InspectorTab.shown(withTasks).contains(.tasks))
    }

    @Test func presentationRelayAndShortcuts() async throws {
      func makePres(_ host: WorkspaceHost, active: Bool = true, slots: WorkspaceSlots = .filled)
        -> (WorkspaceInspectorPresentation, NSView)
      {
        let pres = WorkspaceInspectorPresentation(
          state: ConvSt(header: .init(id: "s", title: "Session")), actions: ConversationActions(),
          slots: slots, isPresented: host.bind(\.isPresented), tab: host.bind(\.tab),
          preferredWidth: .local(nil))
        return (
          pres,
          pres.makeView(
            content: NSTextField(labelWithString: "conversation"),
            in: NativeViewContext().setting(\.isActiveTabPane, active))
        )
      }
      func isCol(_ win: Win) -> Bool {
        (win.views(NSSplitView.self).first?.delegate as? NSSplitViewController)?.splitViewItems
          .last?.isCollapsed ?? false
      }
      let (first, second, shortHost, inactive) = (
        WorkspaceHost(), WorkspaceHost(), WorkspaceHost(), WorkspaceHost()
      )
      (
        second.isPresented, shortHost.isPresented, shortHost.selectedDocument, inactive.isPresented
      ) = (false, false, "one", false)
      let (_, root) = makePres(first)
      let (cmdShiftF, cmdOpt2) = (
        UIStep.act { try $0.press(keyCode: 3, characters: "f", modifiers: [.command, .shift]) },
        UIStep.act { try $0.press(keyCode: 19, characters: "2", modifiers: [.command, .option]) }
      )
      try await withSlot(root, width: 1_000, height: 600) { win in
        let docPres = makePres(shortHost, slots: cfgSlots { $0.documents = shortHost.documents }).1
        try await win.drive(
          .has("conversation", "files slot"), .exp(!isCol(win)),
          .run { makePres(second).0.update(root, in: .init()) }, .wait,
          .exp(isCol(win) && first.isPresented), .run { second.isPresented = true }, .wait,
          .exp(!isCol(win)), .show(docPres), cmdShiftF,
          .exp(
            shortHost.tab == .search && shortHost.isPresented && shortHost.calls == ["show panel"]),
          cmdOpt2, .exp(shortHost.tab == .changes), .show(makePres(inactive, active: false).1),
          cmdShiftF, cmdOpt2, .exp(!inactive.isPresented && inactive.tab == .files))
      }
      let relay = InspectorColumnRelay()
      var (writes, states) = ([0, 0], [true, false])
      func bind(_ idx: Int) -> NativeValue<Bool> {
        .init(get: { states[idx] }, set: { (writes[idx], states[idx]) = (writes[idx] + 1, $0) })
      }
      let (bind0, bind1) = (bind(0), bind(1))
      relay.hand(bind0)
      relay.isPresented = false
      let firstDone = !states[0] && writes[0] == 1
      states[0] = true
      relay.hand(bind0)
      relay.hand(bind1)
      relay.isPresented = true
      let (watcher, exits, esc, editor) = (
        FullScreenEscapeWatcher.WatcherView(), EditedValue(0),
        FullScreenEscapeWatcher.WatcherView.escapeKeyCode, NSTextView()
      )
      watcher.exit = { exits.value += 1 }
      let inactiveEsc = watcher.handle(keyCode: esc, modifiers: [], responder: nil)
      watcher.isActive = true
      let editableEsc = watcher.handle(keyCode: esc, modifiers: [], responder: editor)
      editor.isEditable = false
      #expect(
        firstDone && !states[1] && writes[1] == 0 && !inactiveEsc && !editableEsc
          && watcher.handle(keyCode: esc, modifiers: [], responder: editor)
          && !watcher.handle(keyCode: esc, modifiers: .command, responder: nil) && exits.value == 1)
    }

    @Test func sessionInspectorAndPlanAccordion() async throws {
      let (empty, opened) = (ConvSt(header: SessHdr(id: "sess-1", title: "S")), ActionLog())
      var acts = ConversationActions()
      acts.openSession = { opened.record($0) }
      let full = ConvSt(
        header: SessHdr(
          id: "sess-1", title: "S", failureMessage: "Out of memory",
          settings: SessionSettings(
            harness: "claude", baseModel: "opus", reasoningEffort: .value(value: "high"),
            hostOnline: true, runnerOnline: false, routingMode: "fast")),
        rows: [
          Row(
            id: "b", role: .tool,
            activity: Activity(
              kind: .clientTask, title: "Stopped", status: "completed",
              details: [.init(id: "d", title: "Log", text: "Task finished")]), isActivityOnly: true)
        ],
        sections: [
          evtSec(
            "files-a", "Files", "2 files in repo", ("1", "src/new.swift", "added"),
            ("2", "src/edit.swift", "modified")),
          EventSection(id: "child-a", title: "Tester", summary: "Running", sessionId: "child-1"),
          evtSec(
            "usage", "Usage", "", ("context_tokens", "", "500"), ("context_window", "", "1000"),
            ("total_cost_usd", "", "1.5")),
          evtSec("details", "Detailed", "More", ("d", "Inner", "Inner text")),
        ])
      let plan = evtSec(
        "todos", "Plan", "", ("1", "Completed: first", "Read the code"),
        ("2", "In progress: second", "Write the test"), ("3", "Pending: third", "Ship it"))
      var emptyPlan = plan
      emptyPlan.details = []
      let parentPanel = AgentsPanel(
        state: ConvSt(
          header: SessHdr(id: "s", title: "S", settings: SessionSettings(parentId: "parent")))
      ) { opened.record($0) }.makeView()
      try await withSlot(
        SessionInspectorView(state: empty, actions: ConversationActions()).makeView(), width: 500,
        height: 1_100
      ) {
        try await $0.drive(
          .see(["sess-1"], hidden: ["Harness", "Usage"]),
          .act { try $0.click(try $0.first(MacToolCopyButton.self)) },
          .exp(copiedText() == "sess-1"),
          .show(SessionInspectorView(state: full, actions: acts).makeView()),
          .see(
            ["opus", "High", "Fast", "Out of memory", "500 of 1,000 context tokens", "$1.50"],
            hidden: ["Inner text"]), .btnID("inspector-section-child-a"), opened.got(["child-1"]),
          .act {
            try $0.click(
              try #require(
                $0.views(MacInspectorResourceCell.self).map(\.button).first {
                  $0.accessibilityLabel() == "Detailed, More"
                }))
          }, .slp(0.1), .has("Inner text"), .btnID("inspector-lifecycle"), .slp(0.1),
          .btnID("activity-toggle-b"), .slp(0.1), .has("Task finished"), .show(parentPanel),
          .has("Parent session"), .lastCtl, opened.got(["parent"]),
          .show(PlanAccordion(section: plan).makeView()),
          .see(["Plan \u{00B7} 1 of 3 done", "Write the test"], hidden: ["Ship it"]), .ctl(0),
          .has("Read the code", "Ship it"), .ctl(0), .slp(0.3), .not("Ship it"),
          .show(PlanAccordion(section: emptyPlan).makeView()), .has("Plan \u{00B7} 0 of 0 done"))
      }
    }
  }

  @MainActor @Suite("Inspector Tasks & Agents panels", .serialized)
  struct InspectorTasksAndAgentsPanelTests {
    private static let started = Date(timeIntervalSince1970: 1_795_080_500)
    private static let plan = TaskSt(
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
      var (plan, stopping) = (Self.plan, Self.plan)
      (stopping.canStop, stopping.isStopping) = (false, true)
      let many = (1...50).map {
        TaskRow(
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
      try await withWindow(slot, width: 420, height: 640) { win in
        try await win.drive(
          .wait, .has("Ship the JSON flag", "Run the tests", "Update the docs failed"),
          .btnID("tasks-plan-stop"), .btnID("tasks-row-show-build"),
          .exp(
            log.entries.contains("shown") && log.entries.suffix(2) == ["stop", "chat row_build"]))
        for (state, text, retry) in [
          (TasksPanelState.loaded(stopping), "Stopping\u{2026}", false),
          (.failed("Gone."), "Gone.", true), (.empty, "No tasks yet", false),
        ] {
          slot.show((state, nil), on: win)
          try win.expectShows(text)
          if retry { try win.clickControl(at: 0) }
        }
        slot.show((.loaded(TaskSt(summary: "Progress", fromPlan: true, rows: many)), nil), on: win)
        let strip = try win.first(MacTaskProgressView.self)
        try await win.drive(
          .exp(win.window.makeFirstResponder(strip.buttons[44]) && log.entries.last == "retry"),
          .act { try $0.press(keyCode: 49, characters: " ") }, .wait,
          .exp(
            NSLocationInRange(
              45,
              try win.first(NSTableView.self).rows(in: try win.first(NSTableView.self).visibleRect))
          ))
      }
      func listSrc(_ target: ActionLog, reason: String? = nil) -> InspectorTaskList {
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
      cell.show(listSrc(oldLog, reason: "Already saved"), environment: .init(), width: 420)
      func cellBtn(_ id: String) throws -> NSButton {
        try #require(cell.subviews.first { $0.accessibilityIdentifier() == id } as? NSButton)
      }
      let (btn, graph, menu) = (
        try cellBtn("tasks-plan-stop"), try cellBtn("tasks-plan-graph"),
        try #require(
          (cell.subviews.first { $0.accessibilityIdentifier() == "tasks-plan-menu" }
            as? NSPopUpButton)?.menu)
      )
      let disBefore = menu.items.last?.isEnabled == false
      cell.show(listSrc(curLog, reason: "Already saved"), environment: .init(), width: 420)
      let pressedGraph = graph.accessibilityPerformPress()
      (plan.canStop, plan.canContinue) = (false, true)
      cell.show(listSrc(curLog), environment: .init(), width: 420)
      let enAndCont = menu.items.last?.isEnabled == true && btn.accessibilityPerformPress()
      menu.performActionForItem(at: 1)
      #expect(
        disBefore && pressedGraph && enAndCont && oldLog.entries.isEmpty
          && curLog.entries == ["graph", "continue", "save"])
      var run = WorkflowRunRowState(
        id: "run", sessionID: "first", title: "Release", startedAt: .now, glyph: .running,
        stateLabel: "Running")
      run.steps = [
        .init(id: "build", number: 1, name: "Build"), .init(id: "test", number: 2, name: "Test"),
      ]
      run.steps[0].action = TaskMenuItem(kind: .stop, title: "Stop")
      var (calls, acts) = ([] as [String], WorkflowDetailActions())
      (acts.openTask, acts.taskAction) = (
        { calls.append("\($0) \($1)") }, { calls.append("\($0) \($1) \($2.rawValue)") }
      )
      let host = WorkflowRunStrip(run: run, actions: acts).makeView()
      try withWindow(host, width: 240, height: 80) { win in
        let strip = try win.first(MacTaskProgressView.self)
        let firstBtn = strip.buttons[0]
        try win.click(firstBtn)
        let stale = try #require(firstBtn.menu(for: NSEvent()))
        run.steps.reverse()
        (run.id, run.sessionID, run.steps[1].action) = (
          "replacement", "second", TaskMenuItem(kind: .retry, title: "Retry")
        )
        WorkflowRunStrip(run: run, actions: acts).update(host, in: .init())
        win.settle()
        let pressed = firstBtn.accessibilityPerformPress()
        stale.performActionForItem(at: 0)
        try #require(firstBtn.menu(for: NSEvent())).performActionForItem(at: 0)
        #expect(
          strip.buttons[1] === firstBtn && pressed
            && calls == ["first build", "second build", "second build retry"])
      }
    }

    @Test func agentTreeAndGraph() async throws {
      let base = [
        ATNode(id: "root", name: "Main", activity: .working, statusLabel: "Working", childCount: 2),
        ATNode(
          id: "child", parentID: "root", depth: 1, name: "Explorer", role: .explore,
          activity: .working, statusLabel: "Working", preview: "reading files", childCount: 1),
      ]
      let tree = ATState(
        nodes: base + [
          .init(
            id: "grandchild", parentID: "child", depth: 2, name: "Reader", role: .docs,
            activity: .needsYou, statusLabel: "Needs you"),
          .init(
            id: "settled", parentID: "root", depth: 1, name: "Tester", role: .test,
            activity: .failed, statusLabel: "Failed", statusDetail: "tunnel closed",
            isSettled: true, routedModel: "fast-model"),
        ], currentID: "settled")
      let graphTree = ATState(
        nodes: base + [
          .init(
            id: "done", parentID: "root", depth: 1, name: "Finished", activity: .done,
            statusLabel: "Done", isSettled: true)
        ], currentID: "root")
      func showsRow(_ txt: String, in win: Win) -> Bool {
        win.views(NSTextField.self).contains {
          !$0.isHiddenOrHasHiddenAncestor && $0.stringValue == txt
        }
      }
      var (updated, errored) = (tree, tree)
      (
        updated.currentID, updated.nodes[1].preview, updated.nodes[1].routedModel,
        errored.errorMessage
      ) = ("child", "Review complete", "review-model", "boom")
      let (opened, refreshes) = (ActionLog(), EditedValue(0))
      let acts = AgentTreeActions(open: { opened.record($0) }, refresh: { refreshes.value += 1 })
      let panel = AgentTreePanel(state: tree, actions: acts).makeView()
      try await withSlot(panel, width: 700, height: 500) { win in
        try await win.drive(
          .vis("agents.child-child", "agents.main", "agents.child-settled"), .ctl(0),
          opened.got(["child", "root"]), .exp(refreshes.value == 1))
        let explorer = try win.button("agents.child-child", visibleOnly: true)
        try await win.drive(
          .vis("agents.fold-child"), .wait,
          .exp(!showsRow("Reader", in: win) && showsRow("Tester", in: win)),
          .run { AgentTreePanel(state: updated, actions: acts).update(panel, in: .init()) }, .tick,
          .exp(try win.button("agents.child-child", visibleOnly: true) === explorer),
          .exp(showsRow("Review complete", in: win) && !showsRow("Reader", in: win)),
          .vis("agents.fold-child"), .wait, .exp(showsRow("Reader", in: win)),
          .show(AgentTreePanel(state: errored, actions: AgentTreeActions()).makeView()),
          .exp(showsRow("Couldn't refresh: boom", in: win) && showsRow("Explorer", in: win)),
          .exp(try !win.button("agents.child-child", visibleOnly: true).isEnabled),
          .show(
            AgentTreePanel(state: graphTree, actions: AgentTreeActions(open: { opened.record($0) }))
              .makeView()))
        let picker = try #require(win.controlFrames.first)
        try await win.drive(
          .act { try $0.click(CGPoint(x: picker.maxX - 6, y: picker.midY)) }, .exp(win.list == nil),
          .act {
            for id in ["child", "done", "root"] {
              try $0.click(try $0.view(AgentGraphButton.self, id: "agent-graph.\(id)"))
            }
          })
        let (hits, scroll) = (opened.take(), try win.first(NSScrollView.self))
        let wid = { scroll.documentView?.frame.width ?? 0 }
        let actual = wid()
        try await win.drive(
          .exp(Set(hits) == ["child", "done"] && hits.count == 2),
          .ctl(win.controlFrames.count - 3), .exp(wid() > actual), .lastCtl, .exp(wid() == actual),
          .act { for _ in 0..<8 { try $0.clickControl(at: $0.controlFrames.count - 2) } },
          .exp(wid() < actual && wid() >= actual * 0.4),
          .act { try $0.click(CGPoint(x: picker.minX + 6, y: picker.midY)) }, .exp(win.list != nil))
      }
    }
  }
#endif
