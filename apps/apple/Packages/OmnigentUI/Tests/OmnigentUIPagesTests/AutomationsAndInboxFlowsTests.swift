import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import Testing

@testable import OmnigentUIComponents
@testable import OmnigentUITestSupport

private typealias DecisionCard = OmnigentUIComponents.DecisionCard

#if os(macOS)
  import AppKit
  import Observation
  import OmnigentViewTesting
  import OmnigentViewTextReading
#endif

@Suite("Inbox cross-platform triage rules")
struct InboxTriageLogicTests {
  @Test func triageRules() {
    let now = PreviewData.now
    func item(
      _ id: String, kind: InboxItem.Kind = .unread, preview: String = "Preview",
      age: TimeInterval = 60, decision: DecisionCard? = nil
    ) -> InboxItem {
      InboxItem(
        id: id, kind: kind, sessionId: "session-\(id)", sessionTitle: "Title \(id)",
        preview: preview, date: now.addingTimeInterval(-age), decision: decision)
    }
    func approval(_ id: String, plan: String? = nil) -> DecisionCard {
      var card = DecisionCard(
        id: id, carryingSessionId: "session-\(id)", title: "Allow?", detail: "Details",
        kind: .approval)
      card.permissions.plan = plan
      return card
    }
    var (sending, read, waiting, advisor, comment, failure) = (
      item("sending"), item("seen", kind: .suggestion), item("q", kind: .question),
      item("advisor", kind: .suggestion), item("comment", kind: .comment, preview: ""),
      item("f", kind: .automationFailure, preview: "")
    )
    (sending.reply, read.isUnread) = (.sending, false)
    advisor.suggestion = InboxSuggestion(
      kindLabel: "Omni Advisor \u{00B7} Reminder", title: "Renew", body: "", isAdvisor: true)
    comment.comment = InboxComment(author: "Rosalind", path: "src/app.rs", body: "Why the retry?")
    failure.automationFailure = InboxAutomationFailure(
      automationID: "t1", name: "Nightly sync", reason: "Host offline")
    let rows = [
      item("session"), item("comment", kind: .comment), item("request", kind: .approval),
      item("question", kind: .question), item("failure", kind: .automationFailure), sending, read,
    ]
    let (plain, plan) = (
      item("a", kind: .approval, decision: approval("a")),
      item("p", kind: .approval, decision: approval("p", plan: "# The plan"))
    )
    let wasUnresolved = waiting.isUnresolved
    waiting.phase = .answered(summary: "Done")
    let all = [advisor, comment, failure, item("req", kind: .approval, decision: approval("req"))]
    for (filter, query, expected) in [
      (InboxFilter.advisor, "", ["advisor"]), (.awaiting, "", ["req"]),
      (.all, "app.rs", ["comment"]), (.all, "nightly", ["f"]),
    ] {
      #expect(InboxTriage.items(all, filter: filter, search: query, now: now).map(\.id) == expected)
    }
    let before = InboxTriage.items(
      [
        item("in1", kind: .approval, age: 600, decision: approval("in1")),
        item("in2", kind: .question, age: 5_400, decision: approval("in2")),
        item("in5", kind: .question, age: 180, decision: approval("in5")),
        item("in3", kind: .comment, age: 90_000),
      ], filter: .all, search: "")
    var (after, failedSel): ([InboxItem], String?) = (before, nil)
    if let idx = after.firstIndex(where: { $0.id == "in2" }) {
      after[idx].phase = .failed(message: "Offline")
      failedSel = InboxTriage.selection("in2", previous: before, current: after)
      after[idx].phase = .answered(summary: "Answered")
    }
    let base: [InboxFilter] = [.all, .unread, .awaiting]
    #expect(
      rows.filter(\.canMarkInBulk).map(\.id) == ["session", "comment", "failure"]
        && plain.canApprove && plain.approvesDirectly && plan.canApprove && !plan.approvesDirectly
        && wasUnresolved && !waiting.isUnresolved
        && InboxFilter.offered(advisorTab: .shown, chosen: .all) == base + [.advisor]
        && InboxFilter.offered(advisorTab: .hidden, chosen: .advisor) == base
        && InboxFilter.effective(.advisor, advisorTab: .hidden) == .all && failedSel == "in2"
        && InboxTriage.selection("in2", previous: before, current: after) == "in5")
  }
}

#if os(macOS)
  @Suite("Automations flows", .serialized)
  @MainActor struct AutomationsFlowsTests {
    private let log = ActionLog()
    private func row(
      _ id: String, paused: Bool = false, lastRun: String? = nil, trigger: Bool = false
    ) -> AutomationRow {
      var item = AutomationRow(
        id: id, name: "Automation \(id)", scheduleText: "Every day at 9:00 AM",
        nextRunText: paused ? nil : "in 8 mins", isPaused: paused)
      (item.lastRunSessionID, item.isTrigger) = (lastRun, trigger)
      return item
    }
    private func editorContext(editing: Bool = false) -> AutomationEditorContext {
      var ctx = AutomationEditorContext(
        agents: [.init(id: "a1", name: "Claude Code"), .init(id: "a2", name: "Codex")],
        supportsSessionModes: true, describe: { "Summary of \($0.preset.title)" },
        isEditing: editing)
      (ctx.hosts, ctx.sandboxLabel, ctx.supportsProjects, ctx.projects, ctx.anchoredScheduling) = (
        [AutomationOption(id: "h1", name: "Build Mac")], "New Sandbox", true,
        [AutomationOption(id: "p1", name: "Docs")], true
      )
      return ctx
    }

    @Test func automationsListFlows() throws {
      let log = log
      var acts = AutomationsActions()
      acts.filter = { log.record("filter \($0.rawValue) [\($1)]") }
      (acts.create, acts.edit, acts.runNow, acts.delete, acts.clone) = (
        log.tap("create blank"), log.tap("edit"), log.tap("run"), log.tap("delete"),
        log.tap("clone")
      )
      acts.setPaused = { log.record("paused \($0) \($1)") }
      acts.sort = { log.record("sort \($0.rawValue)") }
      (acts.openSession, acts.retry, acts.dismissError, acts.loadShared) = (
        log.tap("session"), log.tap("retry"), log.tap("dismiss"), log.tap("load shared")
      )
      var state = AutomationsViewState(
        rows: [row("a", lastRun: "s1"), row("b", paused: true, trigger: true)], hasAny: true)
      state.templates = [triggerTemplate(source: .jira), triggerTemplate(source: .linear)]
      var theirs = row("s")
      theirs.sharedBy = "Ana"
      var shared = state.shared ?? .init()
      shared.rows = [theirs]
      shared.hasAny = true
      state.shared = shared
      let slot = LiveSlot(state) { AutomationsView(state: $0, actions: acts).makeView(in: $1) }
      try withWindow(slot, width: 1_000, height: 800) { screen in
        try screen.clickControl(at: 0)
        try screen.click(segment: 1, of: try #require(screen.segmentedControls.dropFirst().first))
        try screen.replaceText(in: try screen.firstSearch(), with: "br")
        #expect(
          log.entries.first == "create blank" && log.entries.contains("filter active []")
            && log.entries.last == "filter active [br]")
        let sort = try #require(
          screen.popUps.first { (try? screen.titles(inPopUp: $0))?.contains("Name") == true })
        try screen.choose("Name", inPopUp: sort)
        #expect(log.entries.last == "sort name")
        let menus = screen.views(MacAutomationCard.self).sorted {
          $0.convert($0.bounds, to: nil).midY > $1.convert($1.bounds, to: nil).midY
        }.map(\.menuButton)
        let (first, second) = (try #require(menus.first), try #require(menus.last))
        #expect(!(try screen.titles(inPopUp: second)).contains("Run now"))
        _ = log.take()
        for title in ["Run now", "Edit", "Pause", "Open last run", "Clone"] {
          try screen.choose(title, inPopUp: first)
        }
        try screen.choose("Resume", inPopUp: second)
        #expect(
          log.take() == [
            "run a", "edit a", "paused a true", "session s1", "clone a", "paused b false",
          ])
        for (ans, deleted) in [
          (NSApplication.ModalResponse.alertSecondButtonReturn, false),
          (.alertFirstButtonReturn, true),
        ] {
          SystemSideEffects.answer(alert: ans)
          try screen.choose("Delete", inPopUp: first)
          #expect((log.entries.last == "delete a") == deleted)
        }
        let tabs = try screen.first(NSSegmentedControl.self)
        try screen.click(segment: 1, of: tabs)
        #expect(log.entries.last == "load shared")
        try screen.expectShows(
          "Shared by Ana \u{00B7} Every day at 9:00 AM \u{00B7} Next run in 8 mins")
        try screen.click(segment: 2, of: tabs)
        try screen.expectShows("Requires a Linear MCP server.")
        slot.show(
          AutomationsViewState(
            rows: [], hasAny: true, loadError: "Server down", actionError: "Can't pause"),
          on: screen)
        _ = log.take()
        let count = screen.controlFrames.count
        for idx in [count - 2, count - 1] { try screen.clickControl(at: idx) }
        #expect(log.take() == ["dismiss", "retry"])
      }
    }

    @Test func automationDetailFlows() throws {
      var acts = AutomationDetailActions()
      (
        acts.back, acts.edit, acts.delete, acts.runNow, acts.setPaused, acts.retry,
        acts.dismissError
      ) = (
        log.tap("back"), log.tap("edit"), log.tap("delete"), log.tap("run"), log.tap("paused"),
        log.tap("retry"), log.tap("dismiss")
      )
      acts.openPullRequest = { [log] in log.record("pr \($0.absoluteString)") }
      var run = AutomationRunRow(id: "1", indicator: .failed, timestamp: "Today, 8:00 AM")
      (run.sessionID, run.sessionCost, run.needsApproval, run.pullRequestSummary) = (
        "s1", "Session cost $1.23", true, "PR #7 merged"
      )
      run.pullRequests = [
        AutomationRunPullRequest(
          url: try reqURL("https://git.example.com/acme/app/pull/7"), number: "#7",
          title: "Fix", status: "Merged", repository: "acme/app", origin: "Opened by this run")
      ]
      var detail = AutomationDetailState(
        id: "a", name: "Brief", isPaused: false, scheduleText: "Every day at 9:00 AM",
        prompt: "Summarize", agent: "Claude Code", host: "Build Mac")
      detail.runs = [run]
      let slot = LiveSlot(detail) {
        AutomationDetailView(state: $0, actions: acts).makeView(in: $1)
      }
      try withWindow(slot, width: 800, height: 700) { screen in
        for idx in [0, 1, 3] { try screen.clickControl(at: idx) }
        SystemSideEffects.answer(alert: .alertFirstButtonReturn)
        try screen.clickControl(at: 2)
        try screen.click(try screen.firstSwitch())
        try screen.choose("#7 Fix", inPopUp: try #require(screen.popUps.last))
        #expect(
          log.take() == [
            "back", "edit", "run", "delete", "paused true",
            "pr https://git.example.com/acme/app/pull/7",
          ])
        var sharedDetail = detail
        (sharedDetail.sharedBy, sharedDetail.runs) = ("Ana", [])
        slot.show(sharedDetail, on: screen)
        for frame in screen.controlFrames { try screen.click(frame.center) }
        try screen.click(try screen.firstSwitch())
        #expect(log.take() == ["back"])
        var errDetail = detail
        (errDetail.runs, errDetail.actionError, errDetail.runsError) = (
          [], "Can't pause", "Server down"
        )
        slot.show(errDetail, on: screen)
        try screen.expectShows("Can't pause", "Couldn\u{2019}t load run history.")
        for idx in [0, 2] { try screen.clickControl(at: idx) }
        #expect(log.take() == ["dismiss", "retry"])
        var trigDetail = detail
        (trigDetail.isTrigger, trigDetail.runs, trigDetail.configuration) = (
          true, [], [AutomationConfigField(label: "Cost limit per run", value: "$5.00")]
        )
        slot.show(trigDetail, on: screen)
        try screen.expectShows(hidden: ["Run now", "$5.00"])
        try screen.clickElement("automation-detail-configuration")
        try screen.expectShows("$5.00")
      }
    }

    @Test func editorFormAndGuards() throws {
      let (log, draft) = (log, EditedValue(AutomationDraftState()))
      var ctx = editorContext()
      ctx.overrides = AutomationOverrideOptions(
        models: [.init(id: "opus", name: "Opus")], efforts: [.init(id: "high", name: "High")],
        permissionModes: [.init(id: "auto", name: "Auto")])
      ctx.mcpServices = [AutomationMcpOption(id: "github", title: "GitHub", isConnected: true)]
      ctx.ruleConversion = ScheduleRuleConversion(
        text: { "FREQ=DAILY;BYHOUR=\($0.hour);BYMINUTE=0" },
        visual: { $0 == "FREQ=DAILY;BYHOUR=7;BYMINUTE=0" ? ScheduleChoice(hour: 7) : nil },
        summary: { $0.hasPrefix("FREQ=DAILY") ? "Daily, summarized" : nil })
      let typeLog = ActionLog()
      var staleCtx = editorContext()
      staleCtx.triggerTypes = [AutomationOption(id: "jira", name: "Jira")]
      staleCtx.switchTriggerType = { typeLog.record("type \($0 ?? "schedule")") }
      staleCtx.mcpServices = [
        .init(id: "github", title: "GitHub", isConnected: true),
        .init(id: "jira", title: "Jira", isConnected: false),
      ]
      staleCtx.costLimitProblem = "Enter a cost limit greater than zero, or leave it blank."
      staleCtx.mcpProblem = "Sign in to each selected MCP service, or turn it off."
      var seed = AutomationDraftState(name: "Copy", agentID: "gone-agent")
      (seed.hostID, seed.projectID, seed.model, seed.sourceSessionID, seed.sourceSessionTitle) = (
        "gone-host", "gone-project", "gone-model", "s1", "Release notes"
      )
      let staleDraft = EditedValue(seed)
      let kept = EditedValue(AutomationDraftState(schedule: nil, keptRule: "Every 3rd Tuesday"))
      let slot = LiveSlot((draft, ctx)) { pair, viewCtx in
        AutomationEditorSheet(
          draft: pair.0.binding, context: pair.1, save: log.tap("save"), cancel: log.tap("cancel")
        ).makeView(in: viewCtx)
      }
      try withWindow(slot, width: 720, height: 1_500) { screen in
        _ = screen.activeWindow.makeFirstResponder(nil)
        try screen.pressReturn()
        #expect(log.entries.isEmpty)
        try screen.fill("Name your automation", "Brief")
        try screen.replaceText(
          in: try #require(
            screen.textFields.first { $0.placeholderString?.hasPrefix("What") == true }),
          with: "Summarize")
        for (item, titled) in [("Codex", "Choose an agent"), ("Auto", "Default permissions")] {
          try screen.choose(item, inPopUpTitled: titled)
        }
        draft.value.schedule?.end = .count(3)
        let ruleTabs = try #require(
          screen.segmentedControls.first { $0.label(forSegment: 0) == "Visual" })
        try screen.click(segment: 1, of: ruleTabs)
        #expect(draft.value.schedule?.isRule == true)
        try screen.fill(ScheduleRuleFields.example, "FREQ=DAILY;BYHOUR=7;BYMINUTE=0")
        try screen.click(segment: 0, of: ruleTabs)
        #expect(draft.value.schedule == ScheduleChoice(hour: 7, end: .count(3)))
        try screen.clickElement("automation-advanced")
        try screen.choose("Build Mac", inPopUpTitled: "Pick a host")
        try screen.fill("No workspace", "/work")
        #expect(draft.value.hostID == "h1" && draft.value.workspace == "/work")
        for (item, titled) in [
          ("New Sandbox", "Build Mac"), ("Docs", "No project"), ("GitHub", "No MCPs"),
        ] { try screen.choose(item, inPopUpTitled: titled) }
        #expect(
          draft.value.runsInSandbox && draft.value.hostID.isEmpty && draft.value.workspace.isEmpty
            && draft.value.projectID == "p1" && draft.value.mcpServices == ["github"])
        _ = screen.activeWindow.makeFirstResponder(nil)
        try screen.pressReturn()
        try screen.pressEscape()
        #expect(log.take() == ["save", "cancel"])
        slot.show((staleDraft, staleCtx), on: screen)
        try screen.expectShows(
          "Starts from", "Release notes", staleCtx.costLimitProblem ?? "", staleCtx.mcpProblem ?? ""
        )
        let titles = screen.popUps.map(\.title)
        #expect(
          ["gone-agent", "gone-host", "Project unavailable", "gone-model"].allSatisfy(
            titles.contains))
        try screen.fill("No limit", "2.5")
        try screen.choose("Jira", inPopUpTitled: "Schedule")
        #expect(staleDraft.value.maxCost == "2.5" && typeLog.entries == ["type jira"])
        slot.show((kept, editorContext(editing: true)), on: screen)
        for id in ["automation-advanced", "automation-schedule-replace"] {
          try screen.clickElement(id)
        }
        #expect(kept.value.schedule == ScheduleChoice())
      }
    }

    @Test func scheduleFieldsAndTriggerBuilder() async throws {
      let (choice, weekly) = (
        EditedValue(ScheduleChoice()),
        EditedValue(ScheduleChoice(preset: .weekly, weekdays: [.monday]))
      )
      func sched(_ val: EditedValue<ScheduleChoice>, _ anchored: Bool = true) -> NSView {
        ScheduleFields(choice: val.binding, anchoredScheduling: anchored).makeView(in: .init())
      }
      func trigEvent(_ id: String, _ label: String) -> TriggerEvent {
        .init(
          id: id, label: label, authorAction: "", scopeLabel: "in project", scopePlaceholder: "ENG",
          scopePrefix: "", scopeIsGroup: false, hiddenFields: [], target: nil, description: "")
      }
      let core = TriggerTemplate(
        source: .jira, title: "Jira tickets", description: "Watch.", name: "Jira triage",
        events: [
          trigEvent("created", "A ticket is created"), trigEvent("updated", "A ticket is updated"),
        ], scopeLabel: "in project", scopePlaceholder: "ENG", scopeOperators: [],
        fields: [
          .init(
            id: "assignee", label: "Assignee",
            operators: [
              .init(operator: .empty, label: "is unassigned", isValueless: true),
              .init(operator: .is, label: "is", isValueless: false),
            ], placeholder: "name", namePlaceholder: nil),
          .init(
            id: "label", label: "Label",
            operators: [.init(operator: .contains, label: "has", isValueless: false)],
            placeholder: "bug", namePlaceholder: nil),
        ], instructionsPlaceholder: "What each session does", linkBackLabel: "Post a link back",
        itemPlural: "tickets", toolsExample: "", serviceName: "")
      var draftState = AutomationDraftState(name: "Triage", agentID: "a1")
      draftState.trigger = AutomationTriggerDraft(
        source: .jira,
        fields: .init(
          event: "created", scope: "", scopeOperator: nil, conditions: [], target: nil,
          instructions: "", linkBack: true, linkBackTouched: nil))
      let trigDraft = EditedValue(draftState)
      func trigSheet(_ prompt: String) -> NSView {
        var ctx = AutomationEditorContext(
          agents: [.init(id: "a1", name: "Claude Code")], supportsSessionModes: true,
          describe: { _ in "" })
        ctx.trigger = AutomationTriggerTemplate(
          template: core,
          budget: .init(messageMaxChars: 100, instructionsMaxChars: 10, upgradeHint: nil))
        ctx.triggerPrompt = prompt
        return AutomationEditorSheet(
          draft: trigDraft.binding, context: ctx, save: log.tap("save"), cancel: {}
        ).makeView()
      }
      try await withSlot(sched(choice), width: 900, height: 1_500) { screen in
        for (title, check): (String, () -> Bool) in [
          ("Every week", { choice.value.preset == .weekly }),
          ("Interval", { choice.value.isInterval && choice.value.interval == 10 }),
          ("Every day", { true }),
        ] {
          try screen.choose(title, inPopUp: try screen.firstPopUp())
          await screen.settleTasks()
          #expect(check())
        }
        for (title, want) in [
          ("After", .count(2)), ("Never", .never),
        ] as [(String, ScheduleChoice.End)] {
          let endPop = try #require(
            screen.popUps.first { ["Never", "On date", "After"].contains($0.title) })
          try screen.choose(title, inPopUp: endPop)
          await screen.settleTasks()
          #expect(choice.value.end == want)
        }
        screen.show(sched(weekly))
        for idx in [2, 1, 2] { try screen.clickControl(at: idx) }
        screen.show(sched(EditedValue(ScheduleChoice()), false))
        let titles = try screen.titles(inPopUp: try screen.firstPopUp())
        #expect(
          weekly.value.weekdays == [.tuesday] && !titles.contains("Interval")
            && !titles.contains("Custom schedule"))
        screen.show(trigSheet(""))
        let cancel = try #require(screen.controlFrames.last)
        try screen.click(CGPoint(x: cancel.maxX + 30, y: cancel.midY))
        #expect(log.entries.isEmpty)
        try screen.choose("A ticket is updated", inPopUpTitled: "A ticket is created")
        try screen.fill("ENG", "OPS")
        try screen.clickElement("automation-trigger-add-condition")
        try screen.choose("is", inPopUpTitled: "is unassigned")
        try screen.fill("name", "ada")
        try screen.choose("Label", inPopUpTitled: "Assignee")
        let condID = try #require(trigDraft.value.trigger?.conditionIDs.first)
        let firstCondOK =
          trigDraft.value.trigger?.event == "updated" && trigDraft.value.trigger?.scope == "OPS"
          && trigDraft.value.trigger?.conditions.first?.field == "label"
          && trigDraft.value.trigger?.conditions.first?.operator == .contains
        for id in ["automation-trigger-remove-\(condID)", "automation-advanced"] {
          try screen.clickElement(id)
        }
        try screen.choose(
          "One task session for all matches", inPopUpTitled: "New session for each match")
        #expect(
          firstCondOK && trigDraft.value.trigger?.conditions.isEmpty == true
            && trigDraft.value.trigger?.taskSession == true)
        screen.show(trigSheet("Rendered prompt"))
        try screen.clickLastControl()
        let saved = log.take()
        let tabs = try screen.first(NSSegmentedControl.self)
        try screen.click(segment: 1, of: tabs)
        try screen.fill("What each session does", "0123456789x")
        try screen.expectShows("Keep instructions to 10 characters or fewer")
        try screen.click(segment: 0, of: tabs)
        try screen.click(try #require(screen.switches.last))
        let unlinked = trigDraft.value.trigger?.linkBack == false
        try screen.click(segment: 1, of: tabs)
        try screen.clickElement("automation-trigger-edit-prompt")
        #expect(
          saved == ["save"] && unlinked && trigDraft.value.trigger == nil
            && trigDraft.value.prompt == "Rendered prompt")
      }
    }
  }

  @Suite("Inbox UI flows", .serialized)
  @MainActor struct InboxFlowsTests {
    private let log = ActionLog()
    private let store: UserDefaults
    private let now = PreviewData.now
    init() throws { store = try makeScratchDefaults("inbox") }

    private var actions: InboxActions {
      let log = log
      var acts = InboxActions(
        open: { log.record("open \($0.id)") }, markRead: { log.record("read \($0.id)") },
        reply: { log.record("reply \($0.id) [\($1)]") },
        respond: { log.record("respond \($0.id) \($1.summary)") })
      acts.editReply = { log.record("edited \($0.id)") }
      (acts.retry, acts.loadMoreSessions, acts.loadMoreSuggestions, acts.loadMoreAutomations) = (
        log.tap("retry"), log.tap("more"), log.tap("more suggestions"), log.tap("more automations")
      )
      return acts
    }
    private func item(
      _ id: String, kind: InboxItem.Kind = .unread, age: TimeInterval = 60, unread: Bool = true,
      decision: DecisionCard? = nil
    ) -> InboxItem {
      InboxItem(
        id: id, kind: kind, sessionId: "session-\(id)", sessionTitle: "Title \(id)",
        preview: "Preview \(id)", date: now.addingTimeInterval(-age), isUnread: unread,
        decision: decision)
    }
    private func approval(_ id: String, plan: String? = nil) -> DecisionCard {
      var card = DecisionCard(
        id: id, carryingSessionId: "session-\(id)", title: "Allow \(id)?", detail: "Details",
        kind: .approval)
      card.permissions.plan = plan
      return card
    }
    private func liveInbox(_ model: EditedValue<InboxViewState>) -> NSView {
      ObservedSlot {
        model.value
      } apply: { state, slot in
        let view = InboxView(state: state, actions: self.actions, store: self.store)
        slot.mount(make: { view.makeView(in: .init()) }, update: { view.update($0, in: .init()) })
      }
    }

    @Test func rowRepliesCommentsAndDecisions() throws {
      func repliable(_ id: String = "a", reply: InboxReplyPhase = .idle) -> InboxItem {
        var entry = item(id)
        (entry.canReply, entry.reply) = (true, reply)
        return entry
      }
      func rowView(
        _ entry: InboxItem, expanded: Bool = true, draft: EditedValue<String> = EditedValue(""),
        custom: InboxActions? = nil
      ) -> NSView {
        InboxRow(
          item: entry, now: now, actions: custom ?? actions, isSelected: true,
          select: log.tap("selected"), isExpanded: EditedValue(expanded).binding,
          reply: draft.binding
        ).makeView(in: NativeViewContext().setting(\.settingsDefaults, store))
      }
      try withSlot(rowView(repliable(), expanded: false), width: 800, height: 500) { screen in
        @MainActor func show(
          _ entry: InboxItem, draft: EditedValue<String> = EditedValue(""),
          custom: InboxActions? = nil
        ) { screen.show(rowView(entry, draft: draft, custom: custom)) }
        try screen.clickControl(at: 0)
        #expect(MainLoop.settle(until: { screen.textFields.count == 1 }))
        try screen.click(try #require(screen.restingControlFrames().first).center)
        #expect(MainLoop.settle(until: { screen.textFields.isEmpty }))
        show(repliable())
        try screen.fillField("   ")
        try screen.pressReturn()
        #expect(!log.entries.contains { $0.hasPrefix("reply") })
        try screen.fillField("Ship it")
        try screen.pressReturn()
        #expect(log.entries.last == "reply a [Ship it]")
        store.set(true, forKey: ComposerPreferences.submitWithCommandReturnKey)
        let cmdDraft = EditedValue("")
        show(repliable(), draft: cmdDraft)
        try screen.fillField("One")
        try screen.pressReturn()
        #expect(cmdDraft.value.contains("\n"))
        try screen.pressReturn(.command)
        #expect(log.entries.last == "reply a [One\n]")
        show(repliable(reply: .sending), draft: EditedValue("Wait"))
        #expect(!(try screen.firstField()).isEnabled)
        show(repliable(reply: .failed(message: "Host offline")), draft: EditedValue("Retry"))
        try screen.expectShows("Host offline")
        try screen.click(try screen.firstField())
        try screen.type("!")
        #expect(log.entries.contains("edited a"))
        let sentDraft = EditedValue("Done")
        show(repliable(reply: .sent), draft: sentDraft)
        #expect(sentDraft.value.isEmpty && screen.textFields.isEmpty)
        show(item("b"))
        for idx in [1, 2] { try screen.clickControl(at: idx) }
        #expect(log.entries.suffix(2) == ["open b", "read b"])
        var comment = item("c", kind: .comment)
        comment.comment = InboxComment(
          author: "Rosalind", path: "src/app.rs", anchor: "  let retry = 3;\n", body: "Why three?")
        show(comment)
        try screen.expectShows("Rosalind commented on src/app.rs", "Open file")
        show(item("a", kind: .approval, decision: approval("a")))
        for frame in screen.buttonFrames
        where !log.entries.contains(where: { $0.hasPrefix("respond") }) {
          try screen.click(frame.center)
        }
        #expect(log.entries.contains { $0.hasPrefix("respond a") })
        var validated = actions
        validated.validateForm = { card, vals in
          vals["name"] == .text(value: "Ada")
            ? nil : DecisionFormProblem(message: "\(card.id) wants Ada", fieldKey: "name")
        }
        let form = DecisionCard(
          id: "f", carryingSessionId: "session-f", title: "Who?", detail: "Details",
          kind: .form(fields: [.init(key: "name", title: "Name", kind: .text, required: false)]))
        show(item("f", kind: .question, decision: form), custom: validated)
        try screen.clickElement("inbox-decision-review-f")
        try screen.expectShows("f wants Ada")
        try screen.clickElement("inbox-decision-form-submit-f")
        #expect(!log.entries.contains { $0.hasPrefix("respond f") })
        try screen.fillField("Ada")
        try screen.clickElement("inbox-decision-form-submit-f")
        #expect(log.entries.contains { $0.hasPrefix("respond f") })
      }
    }

    @Test func keyboardTriageFeedsFocusAndPaging() async throws {
      let model = EditedValue(
        InboxViewState(
          items: [
            item("a", kind: .approval, age: 10, decision: approval("a")),
            item("p", kind: .approval, age: 20, decision: approval("p", plan: "# Plan")),
            item("u", age: 30, unread: true),
          ], now: now))
      let filterState = InboxViewState(
        items: [
          item("r", kind: .approval, age: 10, unread: false, decision: approval("r")),
          item("u", age: 20), item("x", age: 30, unread: false),
        ], now: now)
      try await withSlot(liveInbox(model), width: 900, height: 900) { screen in
        for ch in ["e", "j", "e", "j", "e"] { try screen.press(keyCode: 0, characters: ch) }
        try screen.pressReturn()
        #expect(
          log.take() == ["respond a \(DecisionResponse.approve.summary)", "read u", "open u"])
        try screen.press(keyCode: 0, characters: "/")
        try screen.type("Title p")
        for _ in 0..<2 { try screen.pressReturn() }
        #expect(log.entries.last == "open p")
        let filterModel = EditedValue(filterState)
        screen.show(liveInbox(filterModel))
        let segs = try screen.first(NSSegmentedControl.self)
        for (seg, shown, hidden) in [(1, "Preview u", "Preview x"), (2, "Preview r", "Preview u")] {
          try screen.click(segment: seg, of: segs)
          try screen.expectShows(shown, hidden: [hidden])
          if seg == 1 { #expect(store.string(forKey: "omnigent.inbox.filter") == "unread") }
        }
        try screen.click(segment: 0, of: segs)
        var suggestion = item("s1", kind: .suggestion, unread: true)
        suggestion.preview = "It expires on Friday."
        suggestion.suggestion = InboxSuggestion(
          kindLabel: "Reminder", title: "Renew the certificate", body: "It expires on **Friday**.",
          links: [.init(title: "Open session", sessionId: "abc", webUrl: nil)],
          actions: ["Renew it", "Later"], sourceTitle: "Cert rotation",
          dismissChoices: [.init(reason: .notNow, label: "Not now")])
        var failure = item("f1", kind: .automationFailure)
        failure.automationFailure = InboxAutomationFailure(
          automationID: "t1", name: "Nightly sync", reason: "Host \u{00B7} The host was offline.")
        var feedState = InboxViewState(items: [suggestion, failure], now: now)
        (
          feedState.failedSessionCount, feedState.hasMoreSessions, feedState.suggestionsFailed,
          feedState.automationsFailed, feedState.hasMoreSuggestions, feedState.hasMoreAutomations
        ) = (2, true, true, true, true, true)
        filterModel.value = feedState
        screen.settle(0.3)
        try screen.expectShows(
          "Renew the certificate", "Cert rotation", "Dismiss", "Renew it", "Nightly sync",
          "The host was offline.", "Open automation", "Retry suggestions", "Retry automations")
        let before = log.entries.count { $0 == "read s1" }
        for _ in 0..<2 {
          try screen.clickButton(id: "inbox-toggle-s1")
          screen.settle(0.2)
        }
        try screen.clickControl(at: 2)
        try screen.clickButton(id: "inbox-load-more")
        #expect(
          log.entries.count { $0 == "read s1" } == before + 1
            && log.entries.suffix(2) == ["retry", "more"])
        var replyItem = item("selected")
        replyItem.canReply = true
        let liveModel = EditedValue(
          InboxViewState(items: [replyItem, item("other", age: 90)], now: now))
        screen.show(liveInbox(liveModel))
        let field = try screen.view(NSTextField.self, id: "inbox-reply-selected")
        try screen.replaceText(in: field, with: "Please")
        let responder = try #require(field.currentEditor())
        liveModel.value.items.insert(item("incoming", age: 1), at: 0)
        screen.settle()
        let keptReplyFocus = screen.window.firstResponder === responder
        try screen.type(" check")
        try screen.pressReturn(.command)
        #expect(keptReplyFocus && log.entries.last == "reply selected [Please check]")
        let formCard = DecisionCard(
          id: "form", carryingSessionId: "session", title: "Who?", detail: "Details",
          kind: .form(fields: [.init(key: "name", title: "Name", kind: .text, required: false)]))
        liveModel.value = InboxViewState(
          items: [item("req", kind: .question, decision: formCard)], now: now)
        await screen.settleTasks()
        let cell = try screen.first(MacInboxExpandedCell.self)
        try screen.clickElement("inbox-decision-review-form")
        await screen.settleTasks()
        let input = try #require(screen.textFields.first { $0.isDescendant(of: cell) })
        try screen.replaceText(in: input, with: "A")
        let editor = try #require(input.currentEditor())
        liveModel.value.items[0].preview = "Updated"
        await screen.settleTasks()
        let keptFormFocus = screen.window.firstResponder === editor
        try screen.type("da")
        #expect(keptFormFocus && input.stringValue == "Ada")
        try screen.clickElement("inbox-decision-collapse-form")
        var pagingState = InboxViewState(items: [item("one")], now: now)
        pagingState.hasMoreSuggestions = true
        liveModel.value = pagingState
        await screen.settleTasks()
        let moreSug = try screen.button("inbox-load-more-suggestions")
        try screen.click(moreSug)
        (liveModel.value.isLoadingMoreSuggestions, liveModel.value.hasMoreAutomations) = (
          true, true
        )
        screen.settle()
        try screen.clickButton(id: "inbox-check-more-automations")
        #expect(
          !moreSug.isEnabled && log.entries.suffix(2) == ["more suggestions", "more automations"])
      }
    }
  }
#endif
