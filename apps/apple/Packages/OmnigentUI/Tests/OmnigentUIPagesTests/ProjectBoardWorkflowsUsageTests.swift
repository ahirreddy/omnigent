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

@Suite("Project board and usage cross-platform rules")
@MainActor
struct ProjectBoardAndUsageLogicTests {
  @Test("Project board lanes order, drag-drop restricts to Unread/Done, and keyboard focus skips empty lanes")
  func boardRules() {
    #expect(
      ProjectBoardLane.allCases.map(\.title) == [
        "Draft", "Needs attention", "Working", "Unread", "Done",
      ])
    var empty = PreviewData.emptyBoardState
    #expect(empty.openingLane == .draft)
    empty.columns[3].cards = PreviewData.boardState.columns[3].cards
    #expect(empty.openingLane == .unread)

    #expect(ProjectBoardDrag.cardID(ProjectBoardDrag.payload("s1")) == "s1")
    #expect(ProjectBoardDrag.cardID("https://example.test") == nil)

    var drops: [String] = []
    var actions = ProjectBoardActions { _ in }
    actions.accepts = { from, to in
      (from == .unread && to == .done) || (from == .done && to == .unread)
    }
    actions.drop = { card, lane in drops.append("\(card.id) \(lane.rawValue)") }
    var dragging: String? = "board_unread"
    var targeted: ProjectBoardLane? = .done
    func laneDrop(_ lane: ProjectBoardLane) -> ProjectBoardLaneDrop {
      ProjectBoardLaneDrop(
        lane: lane, state: PreviewData.boardState, actions: actions,
        dragging: NativeValue(get: { dragging }, set: { dragging = $0 }),
        targeted: NativeValue(get: { targeted }, set: { targeted = $0 }))
    }
    #expect(laneDrop(.working).card("board_unread") == nil)
    #expect(laneDrop(.done).drop("board_unread"))
    #expect(drops == ["board_unread done"] && dragging == nil && targeted == nil)

    var columns = PreviewData.boardState.columns
    #expect(ProjectBoardFocus.next(from: nil, .below, in: columns) == "board_draft")
    #expect(ProjectBoardFocus.next(from: "board_approval", .below, in: columns) == "board_failed")
    columns[2].cards = []
    #expect(ProjectBoardFocus.next(from: "board_approval", .right, in: columns) == "board_unread")
  }

  @Test("Usage timeline aggregates duplicate days, preserves DST gaps, and ignores non-finite values")
  func usageTimeline() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
    let timeline = UsageTimeline(
      [
        DailyCost(day: "2026-03-09", costUsd: 7),
        DailyCost(day: "2026-03-07", costUsd: 1.25),
        DailyCost(day: "2026-03-07", costUsd: 2),
        DailyCost(day: "2026-03-08", costUsd: .nan),
        DailyCost(day: "not-a-day", costUsd: 10),
      ], calendar: calendar)
    #expect(timeline.days == 3 && timeline.points.map(\.offset) == [0, 2])
    #expect(timeline.value(at: 0)?.cost == 3.25)
    #expect(timeline.value(at: 0.5) == nil)
    #expect(timeline.value(at: 0.99)?.cost == 7)
    #expect(timeline.value(at: .nan) == nil)

    func landing(_ label: String) -> String? {
      DailyCost(day: label, costUsd: 1).day(in: calendar).map { date in
        let parts = calendar.dateComponents([.year, .month, .day, .hour], from: date)
        return "\(parts.year ?? -1)/\(parts.month ?? -1)/\(parts.day ?? -1) \(parts.hour ?? -1)"
      }
    }
    #expect(landing("2026-11-04") == "2026/11/4 0")
    #expect(landing("2024-02-29") == "2024/2/29 0")
    #expect(landing("2026-02-29") == nil)
    #expect(UsageSessionSort([KeyPathComparator(\UsageSessionRow.costUSD, order: .reverse)]) == .cost)
    #expect(UsageSessionSort([KeyPathComparator(\UsageSessionRow.updatedAt, order: .reverse)]) == .recent)
  }
}

#if os(macOS)
  @Suite("Project board UI flows", .serialized)
  @MainActor
  struct ProjectBoardFlowsTests {
    private func screen(
      _ state: ProjectBoardViewState = PreviewData.boardState,
      log: EditedValue<[String]>, sources: PagePaletteSources? = nil
    ) -> OffscreenWindow<NSView> {
      SystemSideEffects.reset()
      var actions = ProjectBoardActions { log.value.append("open \($0)") }
      actions.quickView = { log.value.append("quick \($0 ?? "none")") }
      actions.setUnread = { card, unread in log.value.append("unread \(card.id) \(unread)") }
      actions.loadMore = { log.value.append("more") }
      actions.retry = { log.value.append("retry") }
      actions.toggleComposer = { log.value.append("composer") }
      actions.sessions = SessionListActions(fork: { log.value.append("fork \($0.id)") })
      var projectActions = SidebarActions(sessions: SessionListActions())
      projectActions.openProjectSettings = { log.value.append("settings \($0.id)") }

      let view = ProjectBoardView(
        state: state, actions: actions, projectActions: projectActions,
        composer: { NSTextField(labelWithString: "Floating composer") },
        quickView: { NSTextField(labelWithString: "Chat of \($0)") })
      var context = NativeViewContext()
      context.pagePaletteSources = sources
      return OffscreenWindow(view.makeView(in: context), width: 1_440, height: 820, appearance: .aqua)
    }

    @Test("Board cards open, peek in quick view, run context menu, toggle composer, handle errors/paging, and register palette commands")
    func boardInteractions() async throws {
      let log = EditedValue([String]())
      let sources = PagePaletteSources()
      let shown = screen(log: log, sources: sources)
      defer { shown.close() }
      #expect(try shown.shows("Fix flaky SSE reconnect test"))
      #expect(try shown.shownText().contains { $0.contains("2\u{00A0}nested") })

      try shown.clickElement("project-board-card-board_unread")
      let cardFrame = try shown.withAccessibilityTree {
        try shown.accessibilityFrame("project-board-card-board_unread")
      }
      try shown.hover(cardFrame.center)
      try shown.clickElement("project-board-peek-board_unread")
      let menu = try #require(try shown.contextMenu(at: cardFrame.center))
      try shown.choose("Mark as read", in: menu)
      try shown.clickElement("project-board-new-session")
      try shown.clickElement("project-board-settings")
      #expect(
        log.value == [
          "open board_unread", "quick board_unread", "unread board_unread false", "composer",
          "settings proj_docs",
        ])

      try #require(await shown.waitUntil { !sources.visible.isEmpty })
      var paletteState = PaletteViewState(scope: "Server", sessions: [])
      paletteState.quickPickAvailable = true
      let id = PreviewData.boardState.project.id
      let entry = try #require(
        sources.entries(for: paletteState).first { $0.id.hasSuffix("-settings-\(id)") })
      if case .pageCommand(let source, let command) = entry.target {
        sources.perform(source: source, id: command, state: paletteState)
      }
      #expect(log.value.last == "settings \(id)")

      var quickState = PreviewData.boardState
      quickState.quickViewID = "board_unread"
      quickState.isComposerShown = true
      quickState.hasMore = true
      let quickScreen = screen(quickState, log: log)
      defer { quickScreen.close() }
      #expect(try quickScreen.shows("Chat of board_unread") && quickScreen.shows("Floating composer"))
      try quickScreen.clickElement("project-board-quick-view-open")
      try quickScreen.clickElement("project-board-quick-view-close")
      try quickScreen.clickElement("project-board-load-more")
      #expect(log.value.suffix(3) == ["open board_unread", "quick none", "more"])

      var failed = PreviewData.boardState
      failed.phase = .failed(message: "Server unreachable")
      let failedScreen = screen(failed, log: log)
      defer { failedScreen.close() }
      try failedScreen.clickElement("project-board-retry")
      #expect(log.value.last == "retry")
    }
  }

  @Suite("Workflows list, run sheet and detail flows", .serialized)
  @MainActor
  struct WorkflowsFlowsTests {
    private let log = ActionLog()

    @Test("Workflows list opens/searches, filters row menus by draft/shared permissions, runs saved workflows, and renders delete prompt")
    func workflowsListAndRunSheet() throws {
      let log = log
      var actions = WorkflowsActions()
      actions.search = { log.record("search [\($0)]") }
      actions.open = { log.record("open \($0)") }
      actions.run = { log.record("run \($0)") }
      actions.clone = { log.record("clone \($0)") }
      actions.createAutomation = { log.record("automation \($0)") }
      actions.retry = { log.record("retry") }

      SystemSideEffects.reset()
      let screen = OffscreenWindow(
        WorkflowsView(state: PreviewData.workflows, actions: actions).makeView(in: .init()),
        width: 1_000, height: 800)
      defer { screen.close() }
      try screen.clickElement("workflow-wf_review")
      try screen.replaceText(in: try #require(screen.searchFields.first), with: "tr")
      try screen.choose("Run", inPopUp: try #require(screen.popUps.first))
      try screen.choose("Clone", inPopUp: try #require(screen.popUps.dropFirst().first))
      #expect(try screen.titles(inPopUp: try #require(screen.popUps.last)).filter { !$0.isEmpty } == ["Run", "Clone"])
      #expect(log.entries.contains("open wf_review") && log.entries.contains("run wf_triage") && log.entries.contains("clone wf_release"))

      let sent = EditedValue([RunWorkflowRequest]())
      let source = WorkflowRunSource(
        choices: { _ in
          var choices = RunWorkflowChoices()
          choices.rows = PreviewData.workflows.yours.rows.filter { !$0.isDraft }
          choices.hasAny = true
          return choices
        }, run: { sent.value.append($0) })
      let runSheet = OffscreenWindow(
        RunWorkflowSheet(source: source, close: {}).makeView(in: .init()), width: 560, height: 480)
      defer { runSheet.close() }
      try runSheet.clickElement("run-workflow-pick-wf_triage")
      try runSheet.clickElement("run-workflow-run")
      #expect(
        sent.value == [
          RunWorkflowRequest(description: "", reviewPlanFirst: false, savedWorkflowID: "wf_triage")
        ])

      let prompt = WorkflowDeletePrompt.ready(
        id: "wf", name: "Triage", automations: ["Nightly", "Weekly"])
      #expect(prompt.automationsTitle == "This workflow is used by 2 automations")
    }

    @Test("Workflow detail runs/clones/controls runs, handles proposals, locks shared workflows, and starts draft plans")
    func workflowDetailStates() throws {
      let log = EditedValue([String]())
      var actions = WorkflowDetailActions()
      actions.run = { log.value.append("run") }
      actions.clone = { log.value.append("clone") }
      actions.editPlan = { log.value.append("edit plan") }
      actions.savePlan = { log.value.append("save plan") }
      actions.chooseProposedDescription = { log.value.append("proposed \($0)") }
      actions.openSession = { log.value.append("session \($0)") }
      actions.runControl = { log.value.append("control \($0) \($1)") }
      actions.loadMoreRuns = { log.value.append("more runs") }

      func open(_ state: WorkflowDetailState) -> OffscreenWindow<NSView> {
        SystemSideEffects.reset()
        return OffscreenWindow(
          WorkflowDetailView(state: state, actions: actions, planner: nil).makeView(in: .init()),
          width: 1_000, height: 1_600)
      }

      let saved = open(PreviewData.workflowDetail)
      defer { saved.close() }
      try saved.clickElement("workflow-detail-run")
      try saved.clickElement("workflow-detail-clone")
      try saved.clickElement("workflow-run-stop-run_1")
      try saved.clickElement("workflow-runs-more")
      try saved.clickElement("workflow-run-open-run_3")
      #expect(log.value == ["run", "clone", "control run_1 stop", "more runs", "session s_done"])

      log.value = []
      var proposal = PreviewData.workflowDetail
      proposal.proposedDescription = "Rerun it twice."
      proposal.hasUnsavedPlan = true
      proposal.canRun = false
      let propScreen = open(proposal)
      defer { propScreen.close() }
      try propScreen.clickElement("workflow-detail-use-proposed-description")
      try propScreen.clickElement("workflow-save-plan")
      try propScreen.clickElement("workflow-detail-run")
      #expect(log.value == ["proposed true", "save plan"])

      log.value = []
      var shared = PreviewData.workflowDetail
      shared.sharedBy = "Ada Lovelace"
      let sharedScreen = open(shared)
      defer { sharedScreen.close() }
      try sharedScreen.clickElement("workflow-detail-edit")
      #expect(log.value.isEmpty)

      var draft = WorkflowDetailState(id: "wf", name: "Release notes", description: "Draft them.")
      draft.isDraft = true
      let draftScreen = open(draft)
      defer { draftScreen.close() }
      try draftScreen.clickElement("workflow-create-plan")
      #expect(log.value == ["edit plan"])
    }
  }

  @Suite("Usage view flows", .serialized)
  @MainActor
  struct UsageFlowsTests {
    private let log = ActionLog()

    private func session(_ id: String, cost: Double, age: TimeInterval = 60) -> UsageSessionRow {
      UsageSessionRow(
        id: id, title: "Session \(id)", model: "Opus", harness: "Claude", updatedAt: .now - age,
        costUSD: cost, costText: "$\(cost)")
    }

    @Test("Usage switches ranges, clamps custom dates, retries errors, hovers chart, and sorts/opens sessions")
    func usageInteractions() throws {
      let dates = EditedValue<[Date]>([])
      let log = log
      var actions = UsageActions(formatCost: { String(describing: $0) })
      actions.setRange = { range, start, end in
        log.record("range \(range.rawValue)")
        dates.value = [start, end]
      }
      actions.openSession = { log.record("open \($0)") }
      actions.retry = { log.record("retry") }

      SystemSideEffects.reset()
      var context = NativeViewContext()
      context.locale = Locale(identifier: "en_US")
      let screen = OffscreenWindow(
        UsageView(
          state: UsageViewState(
            totalText: "$15.00",
            sessions: [
              session("a", cost: 9, age: 500), session("b", cost: 1, age: 900),
              session("c", cost: 5, age: 60),
            ]),
          actions: actions
        ).makeView(in: context), width: 900, height: 1_100)
      defer { screen.close() }

      let rangePicker = try #require(screen.segmentedControls.first)
      try screen.click(segment: 0, of: rangePicker)
      try screen.click(segment: 4, of: rangePicker)
      #expect(log.entries == ["range week", "range custom"])
      let pickers = screen.allViews.compactMap { $0 as? NSDatePicker }
        .sorted { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX }
      try #require(pickers.count == 2)
      try screen.step(pickers[0], element: 2, upward: true)
      #expect(dates.value[0] <= dates.value[1], "custom start never moves past end")

      let table = try #require(screen.allViews.compactMap { $0 as? NSTableView }.first)
      let header = try #require(table.headerView)
      func openTop() throws {
        let cell = table.frameOfCell(atColumn: 0, row: 0)
        try screen.click(table.convert(CGPoint(x: cell.minX + 20, y: cell.midY), to: screen.host))
      }
      try openTop()
      let costRect = header.headerRect(ofColumn: 4)
      try screen.click(header.convert(costRect.center, to: screen.host))
      try openTop()
      try screen.click(header.convert(costRect.center, to: screen.host))
      try openTop()
      #expect(log.entries.suffix(3).first == "open c")
      #expect(Set(log.entries.suffix(2)) == ["open a", "open b"])

      let chart = OffscreenWindow(
        UsageDailyChart(
          daily: [
            DailyCost(day: "2026-11-01", costUsd: 3.5), DailyCost(day: "2026-11-02", costUsd: 7.25),
          ], formatCost: { "cost \($0)" }
        ).makeView(in: .init()), width: 400, height: 200)
      defer { chart.close() }
      try chart.hover(CGPoint(x: 240, y: 100))
      #expect(try chart.shows("cost 7.25"))

      let failed = OffscreenWindow(
        UsageView(state: UsageViewState(loadError: "Server down"), actions: actions).makeView(
          in: .init()), width: 900, height: 800)
      defer { failed.close() }
      try failed.click(try #require(failed.controlFrames.last).center)
      #expect(log.entries.last == "retry")

      let nonFinite = OffscreenWindow(
        UsageView(
          state: UsageViewState(
            totalText: "$1.00",
            daily: [DailyCost(day: "2026-11-01", costUsd: .nan), DailyCost(day: "2026-11-02", costUsd: .infinity)],
            sessions: [session("x", cost: .nan)]),
          actions: actions
        ).makeView(in: .init()), width: 900, height: 800)
      defer { nonFinite.close() }
      #expect(try nonFinite.shows("Daily cost"))

      let loading = OffscreenWindow(
        UsageView(state: UsageViewState(isLoading: true), actions: actions).makeView(in: .init()),
        width: 900, height: 800)
      defer { loading.close() }
      #expect(try !loading.shows("Total cost"))

      let empty = OffscreenWindow(
        UsageView(state: UsageViewState(), actions: actions).makeView(in: .init()),
        width: 900, height: 800)
      defer { empty.close() }
      #expect(try empty.shows("0 sessions") && empty.shows("No sessions in this range"))
    }

    @Test("Phone usage session list changes sort order, opens rows, and stays non-interactive when read-only")
    func usagePhoneSessionList() throws {
      let phoneLog = ActionLog()
      let order = EditedValue([KeyPathComparator(\UsageSessionRow.updatedAt, order: .reverse)])
      let rows = [session("a", cost: 1), session("b", cost: 9)]
      SystemSideEffects.reset()
      let screen = OffscreenWindow(
        UsageSessionList(
          sessions: rows, sortOrder: order.binding, openSession: { phoneLog.record("open \($0)") }
        ).makeView(in: .init()), width: 400, height: 300)
      defer { screen.close() }
      try screen.choose("Cost", inPopUp: try #require(screen.popUps.first))
      #expect(UsageSessionSort(order.value) == .cost)
      try screen.clickControl(at: 2)
      #expect(phoneLog.entries == ["open b"])

      let readOnly = OffscreenWindow(
        UsageSessionList(
          sessions: [session("a", cost: 1)], sortOrder: order.binding, openSession: nil
        ).makeView(in: .init()), width: 400, height: 300)
      defer { readOnly.close() }
      #expect(readOnly.controlFrames.count == 1, "only the sort menu when read-only")
    }
  }
#endif
