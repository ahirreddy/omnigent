import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import Testing

@testable import OmnigentUIComponents
@testable import OmnigentUITestSupport

private typealias DecisionCard = OmnigentUIComponents.DecisionCard
private typealias AutoSt = AutomationsViewState
private typealias AutoDet = AutomationDetailState
private typealias AutoDraft = AutomationDraftState
private typealias AutoCtx = AutomationEditorContext
private typealias InboxSt = InboxViewState
#if os(macOS)
  import AppKit
  import Observation
  import OmnigentViewTesting
  import OmnigentViewTextReading
#endif
@Suite("Inbox cross-platform triage rules") struct InboxTriageLogicTests {
  @Test func triageRules() {
    let now = PData.now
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
    chk(
      [
        (InboxFilter.advisor, "", ["advisor"]), (.awaiting, "", ["req"]),
        (.all, "app.rs", ["comment"]), (.all, "nightly", ["f"]),
      ].allSatisfy {
        InboxTriage.items(all, filter: $0.0, search: $0.1, now: now).map(\.id) == $0.2
      }, rows.filter(\.canMarkInBulk).map(\.id) == ["session", "comment", "failure"],
      plain.canApprove, plain.approvesDirectly, plan.canApprove, !plan.approvesDirectly,
      wasUnresolved, !waiting.isUnresolved,
      InboxFilter.offered(advisorTab: .shown, chosen: .all) == base + [.advisor],
      InboxFilter.offered(advisorTab: .hidden, chosen: .advisor) == base,
      InboxFilter.effective(.advisor, advisorTab: .hidden) == .all, failedSel == "in2",
      InboxTriage.selection("in2", previous: before, current: after) == "in5")
  }
}
#if os(macOS)
  @Suite("Automations flows", .serialized) @MainActor struct AutomationsFlowsTests {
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
    private func editorContext(editing: Bool = false) -> AutoCtx {
      var env = AutoCtx(
        agents: [.init(id: "a1", name: "Claude Code"), .init(id: "a2", name: "Codex")],
        supportsSessionModes: true, describe: { "Summary of \($0.preset.title)" },
        isEditing: editing)
      (env.hosts, env.sandboxLabel, env.supportsProjects, env.projects, env.anchoredScheduling) = (
        [AutomationOption(id: "h1", name: "Build Mac")], "New Sandbox", true,
        [AutomationOption(id: "p1", name: "Docs")], true
      )
      return env
    }
    @Test func automationsListFlows() async throws {
      let log = log
      var acts = AutomationsActions()
      acts.filter = { log.add("filter \($0.rawValue) [\($1)]") }
      acts.setPaused = { log.add("paused \($0) \($1)") }
      acts.sort = { log.add("sort \($0.rawValue)") }
      (acts.create, acts.edit, acts.runNow, acts.delete, acts.clone) = (
        log.tap("create blank"), log.tap("edit"), log.tap("run"), log.tap("delete"),
        log.tap("clone")
      )
      (acts.openSession, acts.retry, acts.dismissError, acts.loadShared) = (
        log.tap("session"), log.tap("retry"), log.tap("dismiss"), log.tap("load shared")
      )
      var state = AutoSt(
        rows: [row("a", lastRun: "s1"), row("b", paused: true, trigger: true)], hasAny: true)
      state.templates = [triggerTemplate(source: .jira), triggerTemplate(source: .linear)]
      var theirs = row("s")
      theirs.sharedBy = "Ana"
      var shared = state.shared ?? .init()
      (shared.rows, shared.hasAny) = ([theirs], true)
      state.shared = shared
      let slot = LiveSlot(state) { AutomationsView(state: $0, actions: acts).makeView(in: $1) }
      try await withWindow(slot, width: 1_000, height: 800) { scr in
        try await scr.drive(
          .ctl(0),
          .act { try $0.click(segment: 1, of: req($0.segmentedControls.dropFirst().first)) },
          .srch("br"),
          .exp(
            log.entries.first == "create blank" && log.entries.contains("filter active []")
              && log.last == "filter active [br]"),
          .act { win in
            let sort = try req(
              win.popUps.first { (try? win.titles(inPopUp: $0))?.contains("Name") == true })
            try win.choose("Name", inPopUp: sort)
          }, .exp(log.last == "sort name"),
          .act { win in
            let menus = win.views(MacAutomationCard.self).sorted {
              $0.frameIn().midY > $1.frameIn().midY
            }.map(\.menuButton)
            let (first, second) = (try req(menus.first), try req(menus.last))
            _ = (chk(!(try win.titles(inPopUp: second)).contains("Run now")), log.take())
            for title in ["Run now", "Edit", "Pause", "Open last run", "Clone"] {
              try win.choose(title, inPopUp: first)
            }
            try win.choose("Resume", inPopUp: second)
            chk(
              log.take() == [
                "run a", "edit a", "paused a true", "session s1", "clone a", "paused b false",
              ])
            for (ans, deleted) in [
              (ModalResp.alertSecondButtonReturn, false), (.alertFirstButtonReturn, true),
            ] {
              _ = (Side.answer(alert: ans), try win.choose("Delete", inPopUp: first))
              chk((log.last == "delete a") == deleted)
            }
          }, .seg(1), .exp(log.last == "load shared"),
          .has("Shared by Ana \u{00B7} Every day at 9:00 AM \u{00B7} Next run in 8 mins"), .seg(2),
          .has("Requires a Linear MCP server."),
          .act { win in
            slot.show(
              AutoSt(rows: [], hasAny: true, loadError: "Server down", actionError: "Can't pause"),
              on: win)
            _ = log.take()
            let cnt = win.controlFrames.count
            for idx in [cnt - 2, cnt - 1] { try win.clickControl(at: idx) }
          }, log.got(["dismiss", "retry"]))
      }
    }
    @Test func automationDetailFlows() async throws {
      var acts = AutomationDetailActions()
      (
        acts.back, acts.edit, acts.delete, acts.runNow, acts.setPaused, acts.retry,
        acts.dismissError
      ) = (
        log.tap("back"), log.tap("edit"), log.tap("delete"), log.tap("run"), log.tap("paused"),
        log.tap("retry"), log.tap("dismiss")
      )
      acts.openPullRequest = { [log] in log.add("pr \($0.absoluteString)") }
      var run = AutomationRunRow(id: "1", indicator: .failed, timestamp: "Today, 8:00 AM")
      (run.sessionID, run.sessionCost, run.needsApproval, run.pullRequestSummary) = (
        "s1", "Session cost $1.23", true, "PR #7 merged"
      )
      run.pullRequests = [
        .init(
          url: try reqURL("https://git.example.com/acme/app/pull/7"), number: "#7", title: "Fix",
          status: "Merged", repository: "acme/app", origin: "Opened by this run")
      ]
      var detail = AutoDet(
        id: "a", name: "Brief", isPaused: false, scheduleText: "Every day at 9:00 AM",
        prompt: "Summarize", agent: "Claude Code", host: "Build Mac")
      detail.runs = [run]
      let slot = LiveSlot(detail) {
        AutomationDetailView(state: $0, actions: acts).makeView(in: $1)
      }
      @MainActor func det(_ edit: @escaping @MainActor (inout AutoDet) -> Void) -> UIStep {
        .act {
          var next = detail
          next.runs = []
          _ = (edit(&next), slot.show(next, on: $0))
        }
      }
      try await withWindow(slot, width: 800, height: 700) { scr in
        try await scr.drive(
          .ctl(0, 1, 3), .alr1, .ctl(2), .swi(0), .popLast("#7 Fix"),
          log.got([
            "back", "edit", "run", "delete", "paused true",
            "pr https://git.example.com/acme/app/pull/7",
          ]), det { $0.sharedBy = "Ana" },
          .act { for frm in $0.controlFrames { try $0.click(frm.center) } }, .swi(0),
          log.got(["back"]),
          det { ($0.actionError, $0.runsError) = ("Can't pause", "Server down") },
          .has("Can't pause", "Couldn\u{2019}t load run history."), .ctl(0, 2),
          log.got(["dismiss", "retry"]),
          det {
            $0.isTrigger = true
            $0.configuration = [.init(label: "Cost limit per run", value: "$5.00")]
          }, .not("Run now", "$5.00"), .hit("automation-detail-configuration"), .has("$5.00"))
      }
    }
    @Test func editorFormAndGuards() async throws {
      let (log, draft) = (log, Val(AutoDraft()))
      var env = editorContext()
      env.overrides = AutomationOverrideOptions(
        models: [.init(id: "opus", name: "Opus")], efforts: [.init(id: "high", name: "High")],
        permissionModes: [.init(id: "auto", name: "Auto")])
      env.mcpServices = [AutomationMcpOption(id: "github", title: "GitHub", isConnected: true)]
      env.ruleConversion = ScheduleRuleConversion(
        text: { "FREQ=DAILY;BYHOUR=\($0.hour);BYMINUTE=0" },
        visual: { $0 == "FREQ=DAILY;BYHOUR=7;BYMINUTE=0" ? ScheduleChoice(hour: 7) : nil },
        summary: { $0.hasPrefix("FREQ=DAILY") ? "Daily, summarized" : nil })
      let typeLog = ActionLog()
      var staleCtx = editorContext()
      staleCtx.triggerTypes = [AutomationOption(id: "jira", name: "Jira")]
      staleCtx.switchTriggerType = { typeLog.add("type \($0 ?? "schedule")") }
      staleCtx.mcpServices = [
        .init(id: "github", title: "GitHub", isConnected: true),
        .init(id: "jira", title: "Jira", isConnected: false),
      ]
      staleCtx.costLimitProblem = "Enter a cost limit greater than zero, or leave it blank."
      staleCtx.mcpProblem = "Sign in to each selected MCP service, or turn it off."
      var seed = AutoDraft(name: "Copy", agentID: "gone-agent")
      (seed.hostID, seed.projectID, seed.model, seed.sourceSessionID, seed.sourceSessionTitle) = (
        "gone-host", "gone-project", "gone-model", "s1", "Release notes"
      )
      let staleDraft = Val(seed)
      let kept = Val(AutoDraft(schedule: nil, keptRule: "Every 3rd Tuesday"))
      let slot = LiveSlot((draft, env)) { pair, viewCtx in
        AutomationEditorSheet(
          draft: pair.0.binding, context: pair.1, save: log.tap("save"), cancel: log.tap("cancel")
        ).makeView(in: viewCtx)
      }
      @MainActor func ruleTab(_ idx: Int) -> UIStep {
        .act { win in
          let tabs = try req(win.segmentedControls.first { $0.label(forSegment: 0) == "Visual" })
          try win.click(segment: idx, of: tabs)
        }
      }
      try await withWindow(slot, width: 720, height: 1_500) { scr in
        try await scr.drive(
          .blur, .ret, log.none(), .fill("Name your automation", "Brief"),
          .act { win in
            let fld = try req(
              win.textFields.first { $0.placeholderString?.hasPrefix("What") == true })
            try win.replaceText(in: fld, with: "Summarize")
          }, .pop("Codex", "Choose an agent"), .pop("Auto", "Default permissions"),
          .run { draft.value.schedule?.end = .count(3) }, ruleTab(1),
          .exp(draft.value.schedule?.isRule == true),
          .fill(ScheduleRuleFields.example, "FREQ=DAILY;BYHOUR=7;BYMINUTE=0"), ruleTab(0),
          .exp(draft.value.schedule == ScheduleChoice(hour: 7, end: .count(3))),
          .hit("automation-advanced"), .pop("Build Mac", "Pick a host"),
          .fill("No workspace", "/work"),
          .exp(draft.value.hostID == "h1" && draft.value.workspace == "/work"),
          .pop("New Sandbox", "Build Mac"), .pop("Docs", "No project"), .pop("GitHub", "No MCPs"),
          .exp(
            draft.value.runsInSandbox && draft.value.hostID.isEmpty && draft.value.workspace.isEmpty
              && draft.value.projectID == "p1" && draft.value.mcpServices == ["github"]), .blur,
          .ret, .esc, log.got(["save", "cancel"]),
          .act { slot.show((staleDraft, staleCtx), on: $0) },
          .has(
            "Starts from", "Release notes", staleCtx.costLimitProblem ?? "",
            staleCtx.mcpProblem ?? ""),
          .exp(
            ["gone-agent", "gone-host", "Project unavailable", "gone-model"].allSatisfy(
              scr.popUps.map(\.title).contains)), .fill("No limit", "2.5"),
          .pop("Jira", "Schedule"),
          .exp(staleDraft.value.maxCost == "2.5" && typeLog.entries == ["type jira"]),
          .act { slot.show((kept, editorContext(editing: true)), on: $0) },
          .hit("automation-advanced", "automation-schedule-replace"),
          .exp(kept.value.schedule == ScheduleChoice()))
      }
    }
    @Test func scheduleFieldsAndTriggerBuilder() async throws {
      let choice = Val(ScheduleChoice())
      let weekly = Val(ScheduleChoice(preset: .weekly, weekdays: [.monday]))
      func sched(_ val: Val<ScheduleChoice>, _ anchored: Bool = true) -> NSView {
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
      var draftState = AutoDraft(name: "Triage", agentID: "a1")
      draftState.trigger = AutomationTriggerDraft(
        source: .jira,
        fields: .init(
          event: "created", scope: "", scopeOperator: nil, conditions: [], target: nil,
          instructions: "", linkBack: true, linkBackTouched: nil))
      let trigDraft = Val(draftState)
      func trigSheet(_ prompt: String) -> NSView {
        var env = AutoCtx(
          agents: [.init(id: "a1", name: "Claude Code")], supportsSessionModes: true,
          describe: { _ in "" })
        (env.trigger, env.triggerPrompt) = (
          AutomationTriggerTemplate(
            template: core,
            budget: .init(messageMaxChars: 100, instructionsMaxChars: 10, upgradeHint: nil)), prompt
        )
        return AutomationEditorSheet(
          draft: trigDraft.binding, context: env, save: log.tap("save"), cancel: {}
        ).makeView()
      }
      @MainActor func pickEnd(_ title: String) -> UIStep {
        .act { win in
          let pop = try req(win.popUps.first { ["Never", "On date", "After"].contains($0.title) })
          try win.choose(title, inPopUp: pop)
        }
      }
      try await withSlot(sched(choice), width: 900, height: 1_500) { scr in
        try await scr.drive(
          .pick("Every week"), .wait, .exp(choice.value.preset == .weekly), .pick("Interval"),
          .wait, .exp(choice.value.isInterval && choice.value.interval == 10), .pick("Every day"),
          .wait, pickEnd("After"), .wait, .exp(choice.value.end == .count(2)), pickEnd("Never"),
          .wait, .exp(choice.value.end == .never), .show(sched(weekly)), .ctl(2, 1, 2),
          .show(sched(Val(ScheduleChoice()), false)),
          .exp(
            weekly.value.weekdays == [.tuesday]
              && !(try scr.titles(inPopUp: scr.firstPopUp())).contains("Interval")
              && !(try scr.titles(inPopUp: scr.firstPopUp())).contains("Custom schedule")),
          .show(trigSheet("")),
          .act {
            let cancel = try req($0.controlFrames.last)
            try $0.click(pos(cancel.maxX + 30, cancel.midY))
          }, log.none(), .pop("A ticket is updated", "A ticket is created"), .fill("ENG", "OPS"),
          .hit("automation-trigger-add-condition"), .pop("is", "is unassigned"),
          .fill("name", "ada"), .pop("Label", "Assignee"),
          .exp(
            trigDraft.value.trigger?.event == "updated" && trigDraft.value.trigger?.scope == "OPS"
              && trigDraft.value.trigger?.conditions.first?.field == "label"
              && trigDraft.value.trigger?.conditions.first?.operator == .contains),
          .act {
            let condID = try req(trigDraft.value.trigger?.conditionIDs.first)
            try $0.clickElement("automation-trigger-remove-\(condID)")
          }, .hit("automation-advanced"),
          .pop("One task session for all matches", "New session for each match"),
          .exp(
            trigDraft.value.trigger?.conditions.isEmpty == true
              && trigDraft.value.trigger?.taskSession == true), .show(trigSheet("Rendered prompt")),
          .lastCtl, log.got(["save"]), .seg(1), .fill("What each session does", "0123456789x"),
          .has("Keep instructions to 10 characters or fewer"), .seg(0), .swiLast,
          .exp(trigDraft.value.trigger?.linkBack == false), .seg(1),
          .hit("automation-trigger-edit-prompt"),
          .exp(trigDraft.value.trigger == nil && trigDraft.value.prompt == "Rendered prompt"))
      }
    }
  }
  @Suite("Inbox UI flows", .serialized) @MainActor struct InboxFlowsTests {
    private let log = ActionLog()
    private let store: UserDefaults
    private let now = PData.now
    init() throws { store = try makeDefs("inbox") }
    private var actions: InboxActions {
      let log = log
      var acts = InboxActions(
        open: { log.add("open \($0.id)") }, markRead: { log.add("read \($0.id)") },
        reply: { log.add("reply \($0.id) [\($1)]") },
        respond: { log.add("respond \($0.id) \($1.summary)") })
      acts.editReply = { log.add("edited \($0.id)") }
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
    private func liveInbox(_ model: Val<InboxSt>) -> NSView {
      ObservedSlot {
        model.value
      } apply: { state, slot in
        let view = InboxView(state: state, actions: self.actions, store: self.store)
        slot.mount({ view.makeView(in: .init()) }, { view.update($0, in: .init()) })
      }
    }
    @Test func rowRepliesCommentsAndDecisions() async throws {
      func repliable(_ id: String = "a", reply: InboxReplyPhase = .idle) -> InboxItem {
        var entry = item(id)
        (entry.canReply, entry.reply) = (true, reply)
        return entry
      }
      func rowView(
        _ entry: InboxItem, expanded: Bool = true, draft: Val<String> = Val(""),
        custom: InboxActions? = nil
      ) -> NSView {
        InboxRow(
          item: entry, now: now, actions: custom ?? actions, isSelected: true,
          select: log.tap("selected"), isExpanded: Val(expanded).binding, reply: draft.binding
        ).makeView(in: ctx(\.settingsDefaults, store))
      }
      let (cmdDraft, sentDraft) = (Val(""), Val("Done"))
      var comment = item("c", kind: .comment)
      comment.comment = .init(
        author: "Rosalind", path: "src/app.rs", anchor: "  let retry = 3;\n", body: "Why three?")
      var validated = actions
      validated.validateForm = { card, vals in
        vals["name"] == .text(value: "Ada")
          ? nil : DecisionFormProblem(message: "\(card.id) wants Ada", fieldKey: "name")
      }
      let form = DecisionCard(
        id: "f", carryingSessionId: "session-f", title: "Who?", detail: "Details",
        kind: .form(fields: [.init(key: "name", title: "Name", kind: .text, required: false)]))
      try await withSlot(rowView(repliable(), expanded: false), width: 800, height: 500) { scr in
        try await scr.drive(
          .ctl(0), .exp(settled { scr.textFields.count == 1 }),
          .act { try $0.click(req($0.restingControlFrames().first).center) },
          .exp(settled { scr.textFields.isEmpty }), .show(rowView(repliable())), .fld("   "), .ret,
          .exp(!log.entries.contains { $0.hasPrefix("reply") }), .fld("Ship it"), .ret,
          .exp(log.last == "reply a [Ship it]"),
          .run { store.set(true, forKey: ComposerPreferences.submitWithCommandReturnKey) },
          .show(rowView(repliable(), draft: cmdDraft)), .fld("One"), .ret,
          .exp(cmdDraft.value.contains("\n")), .cmdRet, .exp(log.last == "reply a [One\n]"),
          .show(rowView(repliable(reply: .sending), draft: Val("Wait"))),
          .exp(!(try scr.firstField()).isEnabled),
          .show(rowView(repliable(reply: .failed(message: "Host offline")), draft: Val("Retry"))),
          .has("Host offline"), .act { try $0.click($0.firstField()) }, .type("!"),
          .exp(log.entries.contains("edited a")),
          .show(rowView(repliable(reply: .sent), draft: sentDraft)),
          .exp(sentDraft.value.isEmpty && scr.textFields.isEmpty), .show(rowView(item("b"))),
          .ctl(1, 2), .exp(log.entries.suffix(2) == ["open b", "read b"]), .show(rowView(comment)),
          .has("Rosalind commented on src/app.rs", "Open file"),
          .show(rowView(item("a", kind: .approval, decision: approval("a")))),
          .act { win in
            for frm in win.buttonFrames
            where !log.entries.contains(where: { $0.hasPrefix("respond") }) {
              try win.click(frm.center)
            }
          }, .exp(log.entries.contains { $0.hasPrefix("respond a") }),
          .show(rowView(item("f", kind: .question, decision: form), custom: validated)),
          .hit("inbox-decision-review-f"), .has("f wants Ada"),
          .hit("inbox-decision-form-submit-f"),
          .exp(!log.entries.contains { $0.hasPrefix("respond f") }), .fld("Ada"),
          .hit("inbox-decision-form-submit-f"),
          .exp(log.entries.contains { $0.hasPrefix("respond f") }))
      }
    }
    @Test func keyboardTriageFeedsFocusAndPaging() async throws {
      let model = Val(
        InboxSt(
          items: [
            item("a", kind: .approval, age: 10, decision: approval("a")),
            item("p", kind: .approval, age: 20, decision: approval("p", plan: "# Plan")),
            item("u", age: 30, unread: true),
          ], now: now))
      let filterModel = Val(
        InboxSt(
          items: [
            item("r", kind: .approval, age: 10, unread: false, decision: approval("r")),
            item("u", age: 20), item("x", age: 30, unread: false),
          ], now: now))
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
      var feedState = InboxSt(items: [suggestion, failure], now: now)
      (
        feedState.failedSessionCount, feedState.hasMoreSessions, feedState.suggestionsFailed,
        feedState.automationsFailed, feedState.hasMoreSuggestions, feedState.hasMoreAutomations
      ) = (2, true, true, true, true, true)
      var replyItem = item("selected")
      replyItem.canReply = true
      let liveModel = Val(InboxSt(items: [replyItem, item("other", age: 90)], now: now))
      let formCard = DecisionCard(
        id: "form", carryingSessionId: "session", title: "Who?", detail: "Details",
        kind: .form(fields: [.init(key: "name", title: "Name", kind: .text, required: false)]))
      var pagingState = InboxSt(items: [item("one")], now: now)
      pagingState.hasMoreSuggestions = true
      try await withSlot(liveInbox(model), width: 900, height: 900) { scr in
        var before = 0
        try await scr.drive(
          .act {
            for key in ["e", "j", "e", "j", "e"] { try $0.press(keyCode: 0, characters: key) }
          }, .ret, log.got(["respond a \(DecisionResponse.approve.summary)", "read u", "open u"]),
          .act { try $0.press(keyCode: 0, characters: "/") }, .type("Title p"), .ret, .ret,
          .exp(log.last == "open p"), .show(liveInbox(filterModel)), .seg(1),
          .see(["Preview u"], hidden: ["Preview x"]),
          .exp(store.string(forKey: "omnigent.inbox.filter") == "unread"), .seg(2),
          .see(["Preview r"], hidden: ["Preview u"]), .seg(0),
          .run { filterModel.value = feedState }, .slp(0.3),
          .has(
            "Renew the certificate", "Cert rotation", "Dismiss", "Renew it", "Nightly sync",
            "The host was offline.", "Open automation", "Retry suggestions", "Retry automations"),
          .run { before = log.entries.count { $0 == "read s1" } }, .btnID("inbox-toggle-s1"),
          .slp(0.2), .btnID("inbox-toggle-s1"), .slp(0.2), .ctl(2), .btnID("inbox-load-more"),
          .exp(
            log.entries.count { $0 == "read s1" } == before + 1
              && log.entries.suffix(2) == ["retry", "more"]), .show(liveInbox(liveModel)),
          .act { win in
            let fld = try win.view(NSTextField.self, id: "inbox-reply-selected")
            try win.replaceText(in: fld, with: "Please")
            let resp = try req(fld.currentEditor())
            _ = (liveModel.value.items.insert(item("incoming", age: 1), at: 0), win.settle())
            chk(win.responder === resp)
          }, .type(" check"), .cmdRet, .exp(log.last == "reply selected [Please check]"),
          .run {
            liveModel.value = InboxSt(
              items: [item("req", kind: .question, decision: formCard)], now: now)
          }, .wait, .hit("inbox-decision-review-form"), .wait,
          .act { win in
            let cell = try win.first(MacInboxExpandedCell.self)
            let input = try req(win.textFields.first { $0.isDescendant(of: cell) })
            try win.replaceText(in: input, with: "A")
            let editor = try req(input.currentEditor())
            liveModel.value.items[0].preview = "Updated"
            _ = (await win.settleTasks(), chk(win.responder === editor), try win.type("da"))
            chk(input.stringValue == "Ada")
          }, .hit("inbox-decision-collapse-form"), .run { liveModel.value = pagingState }, .wait,
          .btnID("inbox-load-more-suggestions"),
          .run {
            liveModel.value.isLoadingMoreSuggestions = true
            liveModel.value.hasMoreAutomations = true
          }, .tick, .btnID("inbox-check-more-automations"),
          .exp(
            !(try scr.button("inbox-load-more-suggestions")).isEnabled
              && log.entries.suffix(2) == ["more suggestions", "more automations"]))
      }
    }
  }
#endif
