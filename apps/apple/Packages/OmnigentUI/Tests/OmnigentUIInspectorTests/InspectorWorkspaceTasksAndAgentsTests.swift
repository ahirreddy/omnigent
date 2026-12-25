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
private typealias DCard = OmnigentUIComponents.DecisionCard
private typealias TMenu = TaskMenuItem
#if os(macOS)
  import AppKit
  import Observation
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentWorkspaceUI

  private typealias WSlots = WorkspaceSlots
  private typealias CActs = ConversationActions
  private typealias ATActs = AgentTreeActions
  private typealias TCont = TasksPanelContent
  private typealias TList = InspectorTaskList
  private typealias TRows = InspectorTaskRows
#endif
@MainActor @Suite("Inspector cross-platform rules") struct InspectorCrossPlatformRulesTests {
  @Test func defaultsStatusLineAndSections() {
    func state(
      _ status: TurnStatus = .idle, readOnly: Bool = false, fail: String? = nil, rows: [Row] = [],
      decs: [DCard] = []
    ) -> ConvSt {
      ConvSt(
        header: SessHdr(
          id: "s", title: "S", status: status, readOnly: readOnly, failureMessage: fail),
        rows: rows, decisions: decs)
    }
    func line(_ conv: ConvSt) -> SessionStatusLine { SessionStatusLine(conv) }
    let card = PData.subagentCommand
    var (other, answered) = (card, state(decs: [card]))
    (other.core.id, answered.decisionPhases[card.id]) = ("other", .answered(summary: "Yes"))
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
    var runSt = state(.running)
    var doneSt = state(rows: [user, Row(id: "a", role: .assistant, text: "hello")])
    (runSt.sections, doneSt.sections) = ([todos], files)
    chk(
      WorkspacePanelDefault.open.showsPanel(isSheet: false),
      !WorkspacePanelDefault.open.showsPanel(isSheet: true),
      !WorkspacePanelDefault.collapsed.showsPanel(isSheet: false), line(state()).kind == .ready,
      readyKind == .ready, line(state(decs: [card])).text == "Waiting for you · 1 request",
      line(state(readOnly: true, decs: [card, other])).text
        == "Waiting for a response · 2 requests", line(answered).kind == .waiting,
      line(state(.needsResponse)).text == "Waiting for you",
      line(state(fail: "Out of memory")).text == "Failed · Out of memory",
      line(runSt).text == "Running · Writing tests",
      SecRead.todos(todos).map(\.state) == [.completed, .inProgress, .pending],
      line(doneSt).text == "Finished · 4 files changed",
      line(state(rows: [user, Row(id: "a", role: .assistant, text: "hel", interrupted: true)])).text
        == "Stopped", usage.fraction == 0.5, usage.totalCost == 1.25,
      usage.byModel == ["opus: 1", "sonnet: 2"],
      SecRead.Usage(contextTokens: 9, contextWindow: 5, byModel: []).fraction == 1,
      SecRead.Usage(contextTokens: 5, contextWindow: 0, byModel: []).fraction == nil)
  }
  @Test func taskAndAgentTreeRules() throws {
    let step = TaskRow(
      id: "build", number: 1, name: "Build", state: .running, stateLabel: "Running",
      action: TMenu(kind: .stop, title: "Stop"), markerRowID: "build-marker")
    var (native, rich, updated, timed) = (step, step, step, step)
    (native.id, native.native, rich.goal, updated.action, updated.actionTitle) = (
      "review", true, "```swift\nprint(1)\n```", .retry, "Retry"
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
    (_, state.isStopping) = ((running.progress.open(step.id), running.performRun(.stop)), true)
    let stoppingRun = src().header.run
    (state.isStopping, state.canStop) = (false, false)
    src().performRun(.resume)
    let (refreshed, start, now) = (rows([updated]), epoch(10_000), epoch(10_090))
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
    let (root, first) = (try req(layout.centers["root"]), try req(layout.centers["a"]))
    let (second, grand) = (try req(layout.centers["b"]), try req(layout.centers["a1"]))
    let errRows = snap.listRows(collapsed: ["a"]).map(\.id)
    (snap.nodes, snap.errorMessage) = ([nodes[0]], nil)
    chk(
      rows([step, native], exp, showsWF: true).ids == [
        .header, .task("build"), .history("build"), .task("review"), .workflows,
      ],
      rows([native, step], exp).ids == [
        .header, .task("review"), .task("build"), .history("build"),
      ], rows([rich], [rich.id]).ids.last == .formattedHistory(rich.id), running.header.showsSave,
      running.header.saveDisabledReason == "Already saved", stoppingRun == .stopping,
      cmds == ["build", "stop", "continue"], refreshed.task(step.id, offering: .stop) == nil,
      refreshed.task(step.id, offering: .retry) == updated, elapsed == "1m 30s",
      timed.timestamp(at: now) == TaskTimes.stamp(now, now: now),
      tree.visible(collapsed: ["a"]).map(\.id) == ["root", "a", "b"],
      tree.visible(collapsed: ["root"]).map(\.id) == ["root"],
      errRows == [.error, .agent("root"), .agent("a"), .agent("b")],
      root.x == (first.x + second.x) / 2, grand.x == first.x, ATLayout.layout([]).size == .zero,
      snap.listRows(collapsed: []).map(\.id) == [.agent("root"), .hint])
  }
}
#if os(macOS)
  @MainActor @Observable private final class WorkspaceHost {
    var tab: InspectorTab = .files
    var (maximized, isPresented) = (false, true)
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
    private func lbl14(_ txt: String) -> NSView { contentLabel(txt, font: .systemFont(ofSize: 14)) }
    private func panelView(
      _ host: WorkspaceHost, state: ConvSt = sample,
      slots: @escaping @MainActor (WorkspaceHost) -> WSlots = { _ in .filled }
    ) -> NSView {
      let env = Ctx()
      return ObservedSlot { slot in
        let panel = WorkspaceInspector(
          state: state, actions: CActs(), slots: slots(host), tab: host.bind(\.tab),
          maximized: host.bind(\.maximized))
        slot.mount({ panel.makeView(in: env) }, { panel.update($0, in: env) })
      }
    }
    private func inspBtns(_ win: Win) -> [CGRect] {
      win.drawnViews.compactMap { view in
        guard view is NSButton,
          view.axID.hasPrefix("inspector-tab-") || view.axID == "inspector-full-screen"
        else { return nil }
        return view.frameIn(win.host)
      }.sorted { $0.minX < $1.minX }
    }
    private func iTab(_ idx: Int) -> UIStep {
      .act { win in
        let frames = inspBtns(win)
        try #require(frames.indices.contains(idx))
        _ = (try win.click(frames[idx].center), await win.settleTasks())
      }
    }
    private func cfgSlots(_ base: WSlots = .filled, _ edit: (inout WSlots) -> Void) -> WSlots {
      var cfg = base
      edit(&cfg)
      return cfg
    }
    @Test func workspaceTabsFallbacksAndDocuments() async throws {
      let (host, noSearch, hidden) = (WorkspaceHost(), WorkspaceHost(), WorkspaceHost())
      let (linked, docHost) = (WorkspaceHost(), WorkspaceHost())
      (noSearch.tab, hidden.tab, hidden.selectedDocument) = (.search, .pullRequests, "one")
      (linked.selectedDocument, docHost.selectedDocument) = ("two", "two")
      let noSearchView = panelView(noSearch) { _ in WSlots(files: lbl14("files slot")) }
      let hidView = panelView(hidden) { cur in
        cfgSlots { ($0.documents, $0.showsWorkspaceFiles) = (cur.documents, false) }
      }
      let linkView = panelView(linked) { cur in
        cfgSlots(WSlots()) { ($0.showsWorkspaceFiles, $0.linkedDocuments) = (false, cur.documents) }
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
        for (tab, idx) in [(InspectorTab.changes, 1), (.agents, 3), (.search, 5), (.files, 0)] {
          try await win.drive(iTab(idx), .exp(host.tab == tab), .has("\(tab.rawValue) slot"))
        }
        try await win.drive(
          .show(panelView(WorkspaceHost()) { _ in WSlots() }),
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
        let openNew = try win.view(NSPopUpButton.self, id: "inspector-open-new")
        let fullBtn = try win.button("inspector-full-screen")
        let picker = try win.view(NSPopUpButton.self, id: "inspector-select-panel")
        let menu = try win.openMenu(openNew)
        try await win.drive(
          .exp(menu.item(named: "Browser")?.isEnabled == false), .chs("Terminal", menu),
          .clk(fullBtn), .wait, .exp(docHost.maximized && fullBtn.axLbl == "Exit full screen"),
          .act {
            let upMenu = try $0.openMenu(openNew)
            chk(upMenu.item(named: "Browser")?.isEnabled == true)
            try $0.choose("Browser", in: upMenu)
          }, .exp(docHost.calls.suffix(2) == ["terminal", "browser"]),
          .act { try $0.choose("/repo/two.swift", in: $0.openMenu(picker)) }, .wait,
          .has("viewer of two"), .act { try $0.choose("Agents", in: $0.openMenu(picker)) }, .wait,
          .exp(docHost.tab == .agents && docHost.selectedDocument == nil))
      }
    }
    @Test func prRefreshSearchSlotAndTabCounts() async throws {
      let (prHost, searchHost, source) = (
        WorkspaceHost(), WorkspaceHost(), SampleWorkspaceDataSource()
      )
      (prHost.tab, searchHost.tab) = (.pullRequests, .search)
      let model = ContentSearchModel(source: source)
      let prPanel = panelView(prHost) { host in
        WSlots(
          pullRequests: .loaded([], synced: false),
          refreshPullRequests: { host.calls.append("refresh") })
      }
      try await withSlot(prPanel, width: 700, height: 500) { win in
        _ = (try await Task.sleep(for: .milliseconds(30)), win.settle(0.05))
        chk(prHost.calls == ["refresh"])
        for custom in [false, true] {
          win.show(
            panelView(searchHost) { _ in
              cfgSlots {
                $0.setContentSearch(
                  ContentSearchPanel(model: model, source: source, actions: .none, onOpen: { _ in })
                )
                if custom { $0.search = lbl14("Custom search") }
              }
            })
          chk(win.views(MacContentSearchView.self).isEmpty == custom)
          if custom { try win.expectShows("Custom search") }
        }
      }
      var (counted, withTasks) = (Self.sample, WSlots())
      counted.sections = [
        evtSec("files-1", "Files", "", ("a", "a.swift", "M"), ("b", "b.swift", "A")),
        PData.childSection("1", title: "One", state: .working),
        PData.childSection("2", title: "Two", state: .done),
      ]
      counted.pullRequests = [
        .init(
          id: "1", number: 1, title: "T", repo: "r", url: "https://example.test/1", status: .open)
      ]
      withTasks.tasks = TasksSlot { TCont(state: .empty) }
      let labels = InspectorTabLabels(state: counted, slots: WSlots())
      let shownIdx = InspectorTab.shown(withTasks).firstIndex(of: .tasks)
      withTasks.tasks?.isShown = { false }
      chk(
        labels.label(for: .changes) == "Changes (2)", labels.label(for: .agents) == "Agents (1/2)",
        labels.label(for: .pullRequests) == "Pull Requests (1)", shownIdx == 3,
        !InspectorTab.shown(withTasks).contains(.tasks))
    }
    @Test func presentationRelayAndShortcuts() async throws {
      func makePres(_ host: WorkspaceHost, active: Bool = true, slots: WSlots = .filled) -> (
        WorkspaceInspectorPresentation, NSView
      ) {
        let pres = WorkspaceInspectorPresentation(
          state: ConvSt(header: .init(id: "s", title: "Session")), actions: CActs(), slots: slots,
          isPresented: host.bind(\.isPresented), tab: host.bind(\.tab), preferredWidth: .local(nil))
        return (
          pres, pres.makeView(content: lbl("conversation"), in: ctx(\.isActiveTabPane, active))
        )
      }
      func isCol(_ win: Win) -> Bool {
        (win.views(NSSplitView.self).first?.delegate as? NSSplitViewController)?.splitViewItems
          .last?.isCollapsed ?? false
      }
      let (first, second) = (WorkspaceHost(), WorkspaceHost())
      let (shortHost, inactive) = (WorkspaceHost(), WorkspaceHost())
      (second.isPresented, shortHost.isPresented, shortHost.selectedDocument) = (
        false, false, "one"
      )
      inactive.isPresented = false
      let (_, root) = makePres(first)
      let cmdShiftF = UIStep.key(3, "f", [.command, .shift])
      let cmdOpt2 = UIStep.key(19, "2", [.command, .option])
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
      (_, relay.isPresented) = ((relay.hand(bind0), relay.hand(bind1)), true)
      let (watcher, exits) = (FullScreenEscapeWatcher.WatcherView(), Val(0))
      let (esc, editor) = (FullScreenEscapeWatcher.WatcherView.escapeKeyCode, NSTextView())
      watcher.exit = { exits.value += 1 }
      let inactiveEsc = watcher.handle(keyCode: esc, modifiers: [], responder: nil)
      watcher.isActive = true
      let editableEsc = watcher.handle(keyCode: esc, modifiers: [], responder: editor)
      editor.isEditable = false
      chk(firstDone, !states[1], writes[1] == 0, !inactiveEsc, !editableEsc)
      chk(watcher.handle(keyCode: esc, modifiers: [], responder: editor))
      chk(!watcher.handle(keyCode: esc, modifiers: .command, responder: nil), exits.value == 1)
    }
    @Test func sessionInspectorAndPlanAccordion() async throws {
      let (empty, opened) = (ConvSt(header: SessHdr(id: "sess-1", title: "S")), ActionLog())
      var acts = CActs()
      acts.openSession = { opened.add($0) }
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
      ) { opened.add($0) }.makeView()
      try await withSlot(
        SessionInspectorView(state: empty, actions: CActs()).makeView(), width: 500, height: 1_100
      ) {
        try await $0.drive(
          .see(["sess-1"], hidden: ["Harness", "Usage"]),
          .act { try $0.click($0.first(MacToolCopyButton.self)) }, .exp(copiedText() == "sess-1"),
          .show(SessionInspectorView(state: full, actions: acts).makeView()),
          .see(
            ["opus", "High", "Fast", "Out of memory", "500 of 1,000 context tokens", "$1.50"],
            hidden: ["Inner text"]), .btnID("inspector-section-child-a"), opened.got(["child-1"]),
          .act {
            try $0.click(
              req(
                $0.views(MacInspectorResourceCell.self).map(\.button).first {
                  $0.axLbl == "Detailed, More"
                }))
          }, .slp(0.1), .has("Inner text"), .btnID("inspector-lifecycle"), .slp(0.1),
          .btnID("activity-toggle-b"), .slp(0.1), .has("Task finished"), .show(parentPanel),
          .has("Parent session"), .lastCtl, opened.got(["parent"]),
          .show(PlanAccordion(section: plan).makeView()),
          .see(["Plan · 1 of 3 done", "Write the test"], hidden: ["Ship it"]), .ctl(0),
          .has("Read the code", "Ship it"), .ctl(0), .slp(0.3), .not("Ship it"),
          .show(PlanAccordion(section: emptyPlan).makeView()), .has("Plan · 0 of 0 done"))
      }
    }
  }
  @MainActor @Suite("Inspector Tasks & Agents panels", .serialized)
  struct InspectorTasksAndAgentsPanelTests {
    private static let started = epoch(1_795_080_500)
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
          action: TMenu(kind: .stop, title: "Stop")),
        .init(
          id: "docs", number: 3, name: "Update the docs", state: .failed, stateLabel: "Failed",
          detail: .text("Lint broke"), action: TMenu(kind: .retry, title: "Retry")),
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
          content: TCont(
            state: pair.0, taskToShow: pair.1, perform: { log.add("\($0.rawValue) \($1.id)") },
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
          (TasksPanelState.loaded(stopping), "Stopping…", false), (.failed("Gone."), "Gone.", true),
          (.empty, "No tasks yet", false),
        ] {
          _ = (slot.show((state, nil), on: win), try win.expectShows(text))
          if retry { try win.clickControl(at: 0) }
        }
        slot.show((.loaded(TaskSt(summary: "Progress", fromPlan: true, rows: many)), nil), on: win)
        let strip = try win.first(MacTaskProgressView.self)
        try await win.drive(
          .exp(win.focus(strip.buttons[44]) && log.last == "retry"), .key(49, " "), .wait,
          .exp(
            NSLocationInRange(
              45, try win.first(NSTableView.self).rows(in: win.first(NSTableView.self).visibleRect))
          ))
      }
      func listSrc(_ target: ActionLog, reason: String? = nil) -> TList {
        var content = TCont(
          state: .loaded(plan), stop: target.tap("stop"), continuePlan: target.tap("continue"))
        content.graph = WorkflowGraphState(steps: [], edges: [], rows: 0, columns: 0)
        content.saveAsWorkflow = WorkflowSaveSource(
          initialName: plan.planName ?? "", disabledReason: reason, save: { _ in })
        return TList(
          list: plan, content: content, rows: TRows(plan.rows, expanded: [], showsWorkflows: false),
          jump: nil, expanded: [], select: { target.add($0) }, toggle: { _ in },
          openGraph: target.tap("graph"), saveWorkflow: target.tap("save"))
      }
      let cell = MacTaskHeaderCell()
      cell.show(listSrc(oldLog, reason: "Already saved"), environment: .init(), width: 420)
      func cellBtn(_ id: String) throws -> NSButton {
        try req(cell.subviews.first { $0.axID == id } as? NSButton)
      }
      let (btn, graph) = (try cellBtn("tasks-plan-stop"), try cellBtn("tasks-plan-graph"))
      let menu = try req(
        (cell.subviews.first { $0.axID == "tasks-plan-menu" } as? NSPopUpButton)?.menu)
      let disBefore = menu.items.last?.isEnabled == false
      cell.show(listSrc(curLog, reason: "Already saved"), environment: .init(), width: 420)
      let pressedGraph = graph.axPress()
      (plan.canStop, plan.canContinue) = (false, true)
      cell.show(listSrc(curLog), environment: .init(), width: 420)
      let enAndCont = menu.items.last?.isEnabled == true && btn.axPress()
      menu.performActionForItem(at: 1)
      chk(disBefore, pressedGraph, enAndCont, oldLog.entries.isEmpty)
      chk(curLog.entries == ["graph", "continue", "save"])
      var run = WorkflowRunRowState(
        id: "run", sessionID: "first", title: "Release", startedAt: .now, glyph: .running,
        stateLabel: "Running")
      run.steps = [
        .init(id: "build", number: 1, name: "Build"), .init(id: "test", number: 2, name: "Test"),
      ]
      run.steps[0].action = TMenu(kind: .stop, title: "Stop")
      var (calls, acts) = ([] as [String], WorkflowDetailActions())
      acts.openTask = { calls.append("\($0) \($1)") }
      acts.taskAction = { calls.append("\($0) \($1) \($2.rawValue)") }
      let host = WorkflowRunStrip(run: run, actions: acts).makeView()
      try withWindow(host, width: 240, height: 80) { win in
        let strip = try win.first(MacTaskProgressView.self)
        let firstBtn = strip.buttons[0]
        try win.click(firstBtn)
        let stale = try req(firstBtn.menu(for: NSEvent()))
        run.steps.reverse()
        (run.id, run.sessionID) = ("replacement", "second")
        run.steps[1].action = TMenu(kind: .retry, title: "Retry")
        _ = (WorkflowRunStrip(run: run, actions: acts).update(host, in: .init()), win.settle())
        let pressed = firstBtn.axPress()
        stale.performActionForItem(at: 0)
        try req(firstBtn.menu(for: NSEvent())).performActionForItem(at: 0)
        chk(strip.buttons[1] === firstBtn, pressed)
        chk(calls == ["first build", "second build", "second build retry"])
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
      var (updated, errored) = (tree, tree)
      (updated.currentID, updated.nodes[1].preview) = ("child", "Review complete")
      (updated.nodes[1].routedModel, errored.errorMessage) = ("review-model", "boom")
      let (opened, refreshes) = (ActionLog(), Val(0))
      let acts = ATActs(open: { opened.add($0) }, refresh: { refreshes.value += 1 })
      func atPanel(_ state: ATState, _ act: ATActs = .init()) -> NSView {
        AgentTreePanel(state: state, actions: act).makeView()
      }
      let panel = atPanel(tree, acts)
      try await withSlot(panel, width: 700, height: 500) { win in
        try await win.drive(
          .vis("agents.child-child", "agents.main", "agents.child-settled"), .ctl(0),
          opened.got(["child", "root"]), .exp(refreshes.value == 1))
        let explorer = try win.button("agents.child-child", visibleOnly: true)
        try await win.drive(
          .vis("agents.fold-child"), .wait,
          .exp(!win.hasText("Reader", exact: true) && win.hasText("Tester", exact: true)),
          .run { AgentTreePanel(state: updated, actions: acts).update(panel, in: .init()) }, .tick,
          .exp(try win.button("agents.child-child", visibleOnly: true) === explorer),
          .exp(win.hasText("Review complete", exact: true) && !win.hasText("Reader", exact: true)),
          .vis("agents.fold-child"), .wait, .exp(win.hasText("Reader", exact: true)),
          .show(atPanel(errored)),
          .exp(
            win.hasText("Couldn't refresh: boom", exact: true)
              && win.hasText("Explorer", exact: true)),
          .exp(try !win.button("agents.child-child", visibleOnly: true).isEnabled),
          .show(atPanel(graphTree, ATActs(open: { opened.add($0) }))))
        let picker = try req(win.controlFrames.first)
        try await win.drive(
          .clkPt(pos(picker.maxX - 6, picker.midY)), .exp(win.list == nil),
          .act {
            for id in ["child", "done", "root"] {
              try $0.click($0.view(AgentGraphButton.self, id: "agent-graph.\(id)"))
            }
          })
        let (hits, scroll) = (opened.take(), try win.first(NSScrollView.self))
        let wid = { scroll.documentView?.frame.width ?? 0 }
        let actual = wid()
        try await win.drive(
          .exp(Set(hits) == ["child", "done"] && hits.count == 2),
          .ctl(win.controlFrames.count - 3), .exp(wid() > actual), .lastCtl, .exp(wid() == actual),
          .act { for _ in 0..<8 { try $0.clickControl(at: $0.controlFrames.count - 2) } },
          .exp(wid() < actual && wid() >= actual * 0.4), .clkPt(pos(picker.minX + 6, picker.midY)),
          .exp(win.list != nil))
      }
    }
  }
#endif
