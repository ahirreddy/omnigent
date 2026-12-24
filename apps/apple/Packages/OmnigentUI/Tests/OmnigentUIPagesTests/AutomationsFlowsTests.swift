#if os(macOS)
  import AppKit
  import Foundation
  import OmnigentCoreFFI
  import OmnigentPlatform
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  private extension OffscreenWindow {
    var automationMenus: [NSButton] {
      allViews.compactMap { $0 as? MacAutomationCard }
        .sorted { $0.convert($0.bounds, to: nil).midY > $1.convert($1.bounds, to: nil).midY }
        .map(\.menuButton)
    }
  }

  @Suite("Automations list and detail flows", .serialized)
  @MainActor
  struct AutomationsListAndDetailTests {
    private let log = ActionLog()

    private var listActions: AutomationsActions {
      let log = log
      var actions = AutomationsActions()
      actions.filter = { log.record("filter \($0.rawValue) [\($1)]") }
      actions.create = { log.record("create blank") }
      actions.createTrigger = { log.record("trigger \($0)") }
      actions.openDetail = { log.record("detail \($0)") }
      actions.edit = { log.record("edit \($0)") }
      actions.setPaused = { log.record("paused \($0) \($1)") }
      actions.runNow = { log.record("run \($0)") }
      actions.delete = { log.record("delete \($0)") }
      actions.clone = { log.record("clone \($0)") }
      actions.sort = { log.record("sort \($0.rawValue)") }
      actions.openSession = { log.record("session \($0)") }
      actions.retry = { log.record("retry") }
      actions.dismissError = { log.record("dismiss") }
      actions.loadShared = { log.record("load shared") }
      return actions
    }

    private func row(
      _ id: String, paused: Bool = false, lastRun: String? = nil, trigger: Bool = false
    ) -> AutomationRow {
      var row = AutomationRow(
        id: id, name: "Automation \(id)", scheduleText: "Every day at 9:00 AM",
        nextRunText: paused ? nil : "in 8 mins", isPaused: paused)
      row.lastRunSessionID = lastRun
      row.isTrigger = trigger
      return row
    }

    @Test("Automations list filters, searches, sorts, runs row menu actions, confirms delete, and switches Shared/Templates tabs")
    func listInteractions() throws {
      var state = AutomationsViewState(
        rows: [row("a", lastRun: "s1"), row("b", paused: true, trigger: true)], hasAny: true)
      state.templates = [triggerTemplate(source: .jira), triggerTemplate(source: .linear)]
      var shared = SharedAutomationsState()
      var theirs = row("s")
      theirs.sharedBy = "Ana"
      shared.rows = [theirs]
      shared.hasAny = true
      state.shared = shared

      SystemSideEffects.reset()
      let screen = OffscreenWindow(
        AutomationsView(state: state, actions: listActions).makeView(in: .init()),
        width: 1_000, height: 800)
      defer { screen.close() }

      try screen.clickControl(at: 0)  // New
      #expect(log.entries == ["create blank"])

      let filterControl = try #require(screen.segmentedControls.dropFirst().first)
      try screen.click(segment: 1, of: filterControl)
      let search = try #require(screen.allViews.compactMap { $0 as? NSSearchField }.first)
      try screen.replaceText(in: search, with: "br")
      #expect(log.entries.contains("filter active []") && log.entries.last == "filter active [br]")

      let sort = try #require(
        screen.popUps.first { (try? screen.titles(inPopUp: $0))?.contains("Name") == true })
      try screen.choose("Name", inPopUp: sort)
      #expect(log.entries.last == "sort name")

      let menus = screen.automationMenus
      let first = try #require(menus.first)
      let second = try #require(menus.last)
      #expect(try !screen.titles(inPopUp: second).contains("Run now"), "trigger has no Run now")
      for title in ["Run now", "Edit", "Pause", "Open last run", "Clone"] {
        try screen.choose(title, inPopUp: first)
      }
      try screen.choose("Resume", inPopUp: second)
      #expect(
        log.entries.suffix(6) == ["run a", "edit a", "paused a true", "session s1", "clone a", "paused b false"])

      SystemSideEffects.answer(alert: .alertSecondButtonReturn)
      try screen.choose("Delete", inPopUp: first)
      #expect(log.entries.last != "delete a")
      SystemSideEffects.answer(alert: .alertFirstButtonReturn)
      try screen.choose("Delete", inPopUp: first)
      #expect(log.entries.last == "delete a")

      let tabs = try #require(screen.segmentedControls.first)
      try screen.click(segment: 1, of: tabs)  // Shared with me
      #expect(log.entries.last == "load shared")
      #expect(try screen.shows("Shared by Ana \u{00B7} Every day at 9:00 AM \u{00B7} Next run in 8 mins"))

      try screen.click(segment: 2, of: tabs)  // Templates
      #expect(try screen.shows("Requires a Linear MCP server."))

      let errored = OffscreenWindow(
        AutomationsView(
          state: AutomationsViewState(
            rows: [], hasAny: true, loadError: "Server down", actionError: "Can't pause"),
          actions: listActions
        ).makeView(in: .init()), width: 1_000, height: 800)
      defer { errored.close() }
      let count = errored.controlFrames.count
      try errored.clickControl(at: count - 2)
      try errored.clickControl(at: count - 1)
      #expect(log.entries.suffix(2) == ["dismiss", "retry"])
    }

    @Test("Automation detail triggers header actions, confirms delete, pauses/resumes, opens run session/PRs, and locks shared view")
    func detailInteractions() throws {
      let log = log
      var actions = AutomationDetailActions()
      actions.back = { log.record("back") }
      actions.edit = { log.record("edit") }
      actions.delete = { log.record("delete") }
      actions.runNow = { log.record("run") }
      actions.setPaused = { log.record("paused \($0)") }
      actions.openSession = { log.record("session \($0)") }
      actions.openPullRequest = { log.record("pr \($0.absoluteString)") }
      actions.retry = { log.record("retry") }
      actions.dismissError = { log.record("dismiss") }

      var run = AutomationRunRow(id: "1", indicator: .failed, timestamp: "Today, 8:00 AM")
      run.sessionID = "s1"
      run.sessionCost = "Session cost $1.23"
      run.needsApproval = true
      run.pullRequestSummary = "PR #7 merged"
      run.pullRequests = [
        AutomationRunPullRequest(
          url: try #require(URL(string: "https://git.example.com/acme/app/pull/7")), number: "#7",
          title: "Fix", status: "Merged", repository: "acme/app", origin: "Opened by this run")
      ]
      var detail = AutomationDetailState(
        id: "a", name: "Brief", isPaused: false, scheduleText: "Every day at 9:00 AM",
        prompt: "Summarize", agent: "Claude Code", host: "Build Mac")
      detail.runs = [run]

      SystemSideEffects.reset()
      let screen = OffscreenWindow(
        AutomationDetailView(state: detail, actions: actions).makeView(in: .init()),
        width: 800, height: 700)
      defer { screen.close() }
      try screen.clickControl(at: 0)  // back
      try screen.clickControl(at: 1)  // edit
      try screen.clickControl(at: 3)  // run now
      SystemSideEffects.answer(alert: .alertFirstButtonReturn)
      try screen.clickControl(at: 2)  // delete
      try screen.click(try #require(screen.switches.first))
      try screen.choose("#7 Fix", inPopUp: try #require(screen.popUps.last))
      #expect(
        log.entries == [
          "back", "edit", "run", "delete", "paused true",
          "pr https://git.example.com/acme/app/pull/7",
        ])

      var shared = detail
      shared.sharedBy = "Ana"
      shared.runs = []
      let sharedLog = ActionLog()
      var sharedActions = actions
      sharedActions.back = { sharedLog.record("back") }
      sharedActions.edit = { sharedLog.record("edit") }
      sharedActions.delete = { sharedLog.record("delete") }
      sharedActions.runNow = { sharedLog.record("run") }
      sharedActions.setPaused = { sharedLog.record("paused \($0)") }
      let sharedScreen = OffscreenWindow(
        AutomationDetailView(state: shared, actions: sharedActions).makeView(in: .init()),
        width: 800, height: 700)
      defer { sharedScreen.close() }
      for frame in sharedScreen.controlFrames { try sharedScreen.click(frame.center) }
      try sharedScreen.click(try #require(sharedScreen.switches.first))
      #expect(sharedLog.entries == ["back"], "viewer can only navigate back")

      var failed = detail
      failed.runs = []
      failed.actionError = "Can't pause"
      failed.runsError = "Server down"
      let errLog = ActionLog()
      var errActions = AutomationDetailActions()
      errActions.dismissError = { errLog.record("dismiss") }
      errActions.retry = { errLog.record("retry") }
      let errScreen = OffscreenWindow(
        AutomationDetailView(state: failed, actions: errActions).makeView(in: .init()),
        width: 800, height: 700)
      defer { errScreen.close() }
      #expect(try errScreen.shows("Can't pause") && errScreen.shows("Couldn\u{2019}t load run history."))
      try errScreen.clickControl(at: 0)  // dismiss
      try errScreen.clickControl(at: 2)  // retry
      #expect(errLog.entries == ["dismiss", "retry"])

      var triggerDetail = detail
      triggerDetail.isTrigger = true
      triggerDetail.runs = []
      triggerDetail.configuration = [
        AutomationConfigField(label: "Cost limit per run", value: "$5.00")
      ]
      let triggerScreen = OffscreenWindow(
        AutomationDetailView(state: triggerDetail, actions: AutomationDetailActions()).makeView(
          in: .init()), width: 800, height: 700)
      defer { triggerScreen.close() }
      #expect(try !triggerScreen.shows("Run now") && !triggerScreen.shows("$5.00"))
      try triggerScreen.clickElement("automation-detail-configuration")
      #expect(try triggerScreen.shows("$5.00"))
    }
  }

  @Suite("Automation editor, schedule fields and trigger builder", .serialized)
  @MainActor
  struct AutomationsEditorScheduleAndTriggerTests {
    private let log = ActionLog()

    private func editorContext(editing: Bool = false) -> AutomationEditorContext {
      var context = AutomationEditorContext(
        agents: [
          AutomationOption(id: "a1", name: "Claude Code"),
          AutomationOption(id: "a2", name: "Codex"),
        ], supportsSessionModes: true, describe: { "Summary of \($0.preset.title)" },
        isEditing: editing)
      context.hosts = [AutomationOption(id: "h1", name: "Build Mac")]
      context.sandboxLabel = "New Sandbox"
      context.supportsProjects = true
      context.projects = [AutomationOption(id: "p1", name: "Docs")]
      context.anchoredScheduling = true
      return context
    }

    private func popUp(_ screen: OffscreenWindow<NSView>, showing title: String) throws -> NSButton {
      try #require(screen.popUps.first { $0.title == title }, "no picker showing \(title)")
    }

    @Test("Editor requires name/prompt/agent, supports Return/Escape, host vs sandbox, overrides, MCPs, and RRULE toggle")
    func editorCoreAndRuleToggle() throws {
      let log = log
      let draft = EditedValue(AutomationDraftState())
      var context = editorContext()
      context.overrides = AutomationOverrideOptions(
        models: [AutomationOption(id: "opus", name: "Opus")],
        efforts: [AutomationOption(id: "high", name: "High")],
        permissionModes: [AutomationOption(id: "auto", name: "Auto")])
      context.mcpServices = [AutomationMcpOption(id: "github", title: "GitHub", isConnected: true)]
      context.ruleConversion = ScheduleRuleConversion(
        text: { "FREQ=DAILY;BYHOUR=\($0.hour);BYMINUTE=0" },
        visual: { $0 == "FREQ=DAILY;BYHOUR=7;BYMINUTE=0" ? ScheduleChoice(hour: 7) : nil },
        summary: { $0.hasPrefix("FREQ=DAILY") ? "Daily, summarized" : nil })

      SystemSideEffects.reset()
      let screen = OffscreenWindow(
        AutomationEditorSheet(
          draft: draft.binding, context: context, save: { log.record("save") },
          cancel: { log.record("cancel") }
        ).makeView(in: .init()), width: 720, height: 1_500)
      defer { screen.close() }

      _ = screen.activeWindow.makeFirstResponder(nil)
      try screen.press(keyCode: 36, characters: "\r")
      #expect(log.entries.isEmpty, "incomplete form cannot save")

      try screen.replaceText(
        in: try #require(screen.textFields.first { $0.placeholderString == "Name your automation" }),
        with: "Brief")
      try screen.replaceText(
        in: try #require(screen.textFields.first { $0.placeholderString?.hasPrefix("What") == true }),
        with: "Summarize")
      try screen.choose("Codex", inPopUp: try popUp(screen, showing: "Choose an agent"))
      try screen.choose("Auto", inPopUp: try popUp(screen, showing: "Default permissions"))

      // Switch Visual -> RRULE -> Visual keeping end count.
      draft.value.schedule?.end = .count(3)
      let ruleTabs = try #require(
        screen.segmentedControls.first { $0.label(forSegment: 0) == "Visual" })
      try screen.click(segment: 1, of: ruleTabs)
      #expect(draft.value.schedule?.isRule == true)
      let ruleField = try #require(
        screen.textFields.first { $0.placeholderString == ScheduleRuleFields.example })
      try screen.replaceText(in: ruleField, with: "FREQ=DAILY;BYHOUR=7;BYMINUTE=0")
      try screen.click(segment: 0, of: ruleTabs)
      #expect(draft.value.schedule == ScheduleChoice(hour: 7, end: .count(3)))

      // Host placement -> workspace -> Sandbox clears host & workspace.
      try screen.clickElement("automation-advanced")
      try screen.choose("Build Mac", inPopUp: try popUp(screen, showing: "Pick a host"))
      let wsField = try #require(screen.textFields.first { $0.placeholderString == "No workspace" })
      try screen.replaceText(in: wsField, with: "/work")
      #expect(draft.value.hostID == "h1" && draft.value.workspace == "/work")
      try screen.choose("New Sandbox", inPopUp: try popUp(screen, showing: "Build Mac"))
      #expect(draft.value.runsInSandbox && draft.value.hostID.isEmpty && draft.value.workspace.isEmpty)

      try screen.choose("Docs", inPopUp: try popUp(screen, showing: "No project"))
      try screen.choose("GitHub", inPopUp: try popUp(screen, showing: "No MCPs"))
      #expect(draft.value.projectID == "p1" && draft.value.mcpServices == ["github"])

      _ = screen.activeWindow.makeFirstResponder(nil)
      try screen.press(keyCode: 36, characters: "\r")
      try screen.press(keyCode: 53, characters: "\u{1B}")
      #expect(log.entries == ["save", "cancel"])
    }

    @Test("Editor preserves stale selections, handles cost/MCP blockers, session copy, trigger types, and kept rules")
    func editorStaleValuesCostAndSource() throws {
      let typeLog = ActionLog()
      var context = editorContext()
      context.triggerTypes = [AutomationOption(id: "jira", name: "Jira")]
      context.switchTriggerType = { typeLog.record("type \($0 ?? "schedule")") }
      context.mcpServices = [
        AutomationMcpOption(id: "github", title: "GitHub", isConnected: true),
        AutomationMcpOption(id: "jira", title: "Jira", isConnected: false),
      ]
      context.costLimitProblem = "Enter a cost limit greater than zero, or leave it blank."
      context.mcpProblem = "Sign in to each selected MCP service, or turn it off."

      var seed = AutomationDraftState(name: "Copy", agentID: "gone-agent")
      seed.hostID = "gone-host"
      seed.projectID = "gone-project"
      seed.model = "gone-model"
      seed.sourceSessionID = "s1"
      seed.sourceSessionTitle = "Release notes"
      let draft = EditedValue(seed)
      let screen = OffscreenWindow(
        AutomationEditorSheet(draft: draft.binding, context: context, save: {}, cancel: {})
          .makeView(in: .init()), width: 720, height: 1_500)
      defer { screen.close() }
      #expect(try screen.shows("Starts from") && screen.shows("Release notes"))
      #expect(try screen.shows("Enter a cost limit greater than zero, or leave it blank."))
      #expect(try screen.shows("Sign in to each selected MCP service, or turn it off."))
      let titles = screen.popUps.map(\.title)
      for missing in ["gone-agent", "gone-host", "Project unavailable", "gone-model"] {
        #expect(titles.contains(missing), "\(missing) in \(titles)")
      }
      let cost = try #require(screen.textFields.first { $0.placeholderString == "No limit" })
      try screen.replaceText(in: cost, with: "2.5")
      #expect(draft.value.maxCost == "2.5")
      try screen.choose("Jira", inPopUp: try popUp(screen, showing: "Schedule"))
      #expect(typeLog.entries == ["type jira"])

      let kept = EditedValue(AutomationDraftState(schedule: nil, keptRule: "Every 3rd Tuesday"))
      let keptScreen = OffscreenWindow(
        AutomationEditorSheet(
          draft: kept.binding, context: editorContext(editing: true), save: {}, cancel: {}
        ).makeView(in: .init()), width: 720, height: 1_500)
      defer { keptScreen.close() }
      try keptScreen.clickElement("automation-advanced")
      try keptScreen.clickElement("automation-schedule-replace")
      #expect(kept.value.schedule == ScheduleChoice())
    }

    @Test("Schedule fields switch presets, keep at least one weekday, set endings, and honor unanchored limits")
    func scheduleFields() async throws {
      let choice = EditedValue(ScheduleChoice())
      SystemSideEffects.reset()
      let screen = OffscreenWindow(
        ScheduleFields(choice: choice.binding, anchoredScheduling: true).makeView(in: .init()),
        width: 700, height: 700)
      defer { screen.close() }

      try screen.choose("Every week", inPopUp: try #require(screen.popUps.first))
      await screen.settleTasks()
      #expect(choice.value.preset == .weekly)

      try screen.choose("Interval", inPopUp: try #require(screen.popUps.first))
      await screen.settleTasks()
      #expect(choice.value.isInterval && choice.value.interval == 10)

      try screen.choose("Every day", inPopUp: try #require(screen.popUps.first))
      await screen.settleTasks()
      func endsPopUp() throws -> NSButton {
        try #require(screen.popUps.first { ["Never", "On date", "After"].contains($0.title) })
      }
      try screen.choose("After", inPopUp: try endsPopUp())
      await screen.settleTasks()
      #expect(choice.value.end == .count(2))
      try screen.choose("Never", inPopUp: try endsPopUp())
      #expect(choice.value.end == .never)

      let weekly = EditedValue(ScheduleChoice(preset: .weekly, weekdays: [.monday]))
      let weekScreen = OffscreenWindow(
        ScheduleFields(choice: weekly.binding, anchoredScheduling: true).makeView(in: .init()),
        width: 700, height: 700)
      defer { weekScreen.close() }
      try weekScreen.clickControl(at: 2)
      #expect(weekly.value.weekdays == [.monday, .tuesday])
      try weekScreen.clickControl(at: 1)
      try weekScreen.clickControl(at: 2)
      #expect(weekly.value.weekdays == [.tuesday], "last weekday cannot be removed")

      let unanchored = OffscreenWindow(
        ScheduleFields(choice: EditedValue(ScheduleChoice()).binding, anchoredScheduling: false)
          .makeView(in: .init()), width: 700, height: 700)
      defer { unanchored.close() }
      let titles = try unanchored.titles(inPopUp: try #require(unanchored.popUps.first))
      #expect(!titles.contains("Interval") && !titles.contains("Custom schedule"))
    }

    @Test("Trigger builder edits event/scope/conditions/instructions, blocks save without prompt, and converts to prompt")
    func triggerBuilder() throws {
      let core = TriggerTemplate(
        source: .jira, title: "Jira tickets", description: "Watch tickets.", name: "Jira triage",
        events: [
          TriggerEvent(
            id: "created", label: "A ticket is created", authorAction: "", scopeLabel: "in project",
            scopePlaceholder: "ENG", scopePrefix: "", scopeIsGroup: false, hiddenFields: [],
            target: nil, description: ""),
          TriggerEvent(
            id: "updated", label: "A ticket is updated", authorAction: "", scopeLabel: "in project",
            scopePlaceholder: "ENG", scopePrefix: "", scopeIsGroup: false, hiddenFields: [],
            target: nil, description: ""),
        ],
        scopeLabel: "in project", scopePlaceholder: "ENG", scopeOperators: [],
        fields: [
          TriggerConditionField(
            id: "assignee", label: "Assignee",
            operators: [
              TriggerOperatorChoice(operator: .empty, label: "is unassigned", isValueless: true),
              TriggerOperatorChoice(operator: .is, label: "is", isValueless: false),
            ], placeholder: "name", namePlaceholder: nil),
          TriggerConditionField(
            id: "label", label: "Label",
            operators: [TriggerOperatorChoice(operator: .contains, label: "has", isValueless: false)],
            placeholder: "bug", namePlaceholder: nil),
        ],
        instructionsPlaceholder: "What each session does", linkBackLabel: "Post a link back",
        itemPlural: "tickets", toolsExample: "", serviceName: "")
      let template = AutomationTriggerTemplate(
        template: core,
        budget: TriggerMessageBudget(messageMaxChars: 100, instructionsMaxChars: 10, upgradeHint: nil))

      var draftState = AutomationDraftState(name: "Triage", agentID: "a1")
      draftState.trigger = AutomationTriggerDraft(
        source: .jira,
        fields: TriggerFields(
          event: "created", scope: "", scopeOperator: nil, conditions: [], target: nil,
          instructions: "", linkBack: true, linkBackTouched: nil))
      let draft = EditedValue(draftState)

      func makeSheet(prompt: String) -> OffscreenWindow<NSView> {
        var context = AutomationEditorContext(
          agents: [AutomationOption(id: "a1", name: "Claude Code")], supportsSessionModes: true,
          describe: { _ in "" })
        context.trigger = template
        context.triggerPrompt = prompt
        let log = log
        return OffscreenWindow(
          AutomationEditorSheet(
            draft: draft.binding, context: context, save: { log.record("save") }, cancel: {}
          ).makeView(in: .init()), width: 900, height: 1_500)
      }

      let blocked = makeSheet(prompt: "")
      defer { blocked.close() }
      let cancel = try #require(blocked.controlFrames.last)
      try blocked.click(CGPoint(x: cancel.maxX + 30, y: cancel.midY))
      #expect(log.entries.isEmpty, "cannot save without rendered prompt")

      try blocked.choose(
        "A ticket is updated", inPopUp: try popUp(blocked, showing: "A ticket is created"))
      try blocked.replaceText(
        in: try #require(blocked.textFields.first { $0.placeholderString == "ENG" }), with: "OPS")
      try blocked.clickElement("automation-trigger-add-condition")
      try blocked.choose("is", inPopUp: try popUp(blocked, showing: "is unassigned"))
      try blocked.replaceText(
        in: try #require(blocked.textFields.first { $0.placeholderString == "name" }), with: "ada")
      try blocked.choose("Label", inPopUp: try popUp(blocked, showing: "Assignee"))
      #expect(
        draft.value.trigger?.event == "updated" && draft.value.trigger?.scope == "OPS"
          && draft.value.trigger?.conditions.first?.field == "label"
          && draft.value.trigger?.conditions.first?.operator == .contains)
      let condID = try #require(draft.value.trigger?.conditionIDs.first)
      try blocked.clickElement("automation-trigger-remove-\(condID)")
      #expect(draft.value.trigger?.conditions.isEmpty == true)

      try blocked.clickElement("automation-advanced")
      try blocked.choose(
        "One task session for all matches",
        inPopUp: try popUp(blocked, showing: "New session for each match"))
      #expect(draft.value.trigger?.taskSession == true)

      let ready = makeSheet(prompt: "Rendered prompt")
      defer { ready.close() }
      let save = try #require(ready.controlFrames.last)
      try ready.click(save.center)
      #expect(log.entries == ["save"])

      let tabs = try #require(ready.segmentedControls.first)
      try ready.click(segment: 1, of: tabs)
      try ready.replaceText(
        in: try #require(ready.textFields.first { $0.placeholderString == "What each session does" }),
        with: "0123456789x")
      #expect(try ready.shows("Keep instructions to 10 characters or fewer"))
      try ready.click(segment: 0, of: tabs)
      try ready.click(try #require(ready.switches.last))
      #expect(draft.value.trigger?.linkBack == false)
      try ready.click(segment: 1, of: tabs)
      try ready.clickElement("automation-trigger-edit-prompt")
      #expect(draft.value.trigger == nil && draft.value.prompt == "Rendered prompt")
    }
  }
#endif
