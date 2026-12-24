import enum OmnigentCoreFFI.ActivityKind
import enum OmnigentCoreFFI.WorkspaceChangeStatus
import struct OmnigentCoreFFI.QuestionReply
import struct OmnigentCoreFFI.SessionHeader
import struct OmnigentCoreFFI.WorkspaceChangeTotals
import struct OmnigentCoreFFI.WorkspaceChangedFile
import struct OmnigentCoreFFI.WorkspaceChanges
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentWorkspaceUI
import Testing

@testable import OmnigentUIComponents

#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading

  @testable import OmnigentUITestSupport
#elseif os(iOS)
  import OmnigentViewTesting
  import UIKit

  @testable import OmnigentUITestSupport
#endif

@MainActor
private func overviewWindow(
  _ content: NativeView, defaults: UserDefaults, inspector: Bool = false, offered: Bool = true
) -> NativeView {
  let chrome = SessionChrome(
    state: PreviewData.conversation, extras: ConversationExtras(),
    actions: ConversationActions(), mode: .constant(.chat),
    showsInspector: .constant(inspector), inspectorTab: .constant(.files), fork: .constant(nil))
  var context = NativeViewContext()
  context.offersSessionOverview = offered
  context.settingsDefaults = defaults
  let sidebar = WindowSidebarVisibility(defaults: defaults)
  sidebar.restore(isHidden: true)
  context.windowSidebarVisibility = sidebar
  return AppShell(
    sidebar: SidebarViewState(list: SessionListViewState(sessions: [])),
    selection: .constant(.session(chrome.state.header.id)), searchText: .constant(""),
    actions: SidebarActions(sessions: SessionListActions())
  ) { _, context in
    let view = SessionChromeView(content: content)
    view.update(chrome, in: context)
    return view
  }.makeView(in: context)
}

#if os(macOS)
  @Suite("Transcript settings", .serialized)
  @MainActor
  struct TranscriptSettingsTests {
    private func privateDefaults() throws -> UserDefaults {
      try #require(UserDefaults(suiteName: "transcript-settings-\(UUID().uuidString)"))
    }

    @Test("Restored window style overrides device default until cleared, and title menu switches it")
    func windowStyleOverrideAndTitleMenu() throws {
      let style = NativeValue.local("cli")
      let preferences = TranscriptPreferences(defaults: try privateDefaults())
      preferences.style = .chat
      var context = NativeViewContext()
      context.windowTranscriptStyle = style
      context.transcriptAppearance(from: preferences)
      #expect(context.transcriptAppearance.isCLI && context.transcriptWindow?.style == .cli)
      style.value = ""
      context.transcriptAppearance(from: preferences)
      #expect(!context.transcriptAppearance.isCLI && context.transcriptWindow?.style == .chat)

      var stored = ""
      let store = TranscriptWindowStyleStore()
      store.storage = NativeValue(get: { stored }, set: { stored = $0 })
      let menu = NSMenu()
      MacTabMenu.append(
        transcriptTitleMenuItems(
          TranscriptTitleMenu(
            window: TranscriptWindowControls(style: .chat, preferences: preferences, window: store),
            openAppearance: nil)), to: menu)
      try #require(titles(of: menu) == ["Use CLI Style"])
      menu.performActionForItem(at: 0)
      #expect(stored == TranscriptStyle.cli.rawValue && preferences.style == .chat)
    }

    @Test("Transcript settings section switches style controls and displays preference read errors")
    func settingsSectionControlsAndReadErrors() throws {
      let defaults = try privateDefaults()
      defaults.set("invalid-style", forKey: TranscriptPreferences.styleKey)
      let preferences = TranscriptPreferences(defaults: defaults)
      #expect(preferences.readErrors.count == 1)

      let section = TranscriptSettingsSection(preferences: preferences)
      let view = section.makeView(in: NativeViewContext())
      let screen = OffscreenWindow(view, width: 480, height: 420)
      defer { screen.close() }
      #expect(try screen.shows("Text size"))
      #expect(try screen.shows("Chat shows your messages in bubbles on the right."))
      #expect(try screen.shows(preferences.readErrors[0].description))

      let picker = try #require(
        screen.allViews.compactMap { $0 as? NSSegmentedControl }.first {
          $0.accessibilityIdentifier() == "settings.transcript-style"
        })
      picker.selectedSegment = 1
      _ = picker.sendAction(picker.action, to: picker.target)
      section.update(view, in: NativeViewContext())
      screen.settle()
      #expect(preferences.style == .cli)
      #expect(try screen.shows("CLI font size"))
      #expect(try screen.shows("CLI shows the conversation like a terminal."))
    }

    @Test("ConversationScreen switches terminal mode cleanly, routes sendCommand, and gates nested agents")
    func conversationScreenModeSwitchAndSendCommand() throws {
      let log = HostLog()
      var state = PreviewData.conversation
      state.terminal = .ready
      let draft = ComposerDraft(.local("Follow up"))
      let mode = NativeValue.local(SessionViewMode.chat)
      var composer = ComposerViewState()
      var actions = ComposerActions(send: { log.add("send") })

      func makeScreen() -> ConversationScreen {
        ConversationScreen(
          state: state, composer: composer, draft: draft,
          showsInspector: .constant(false), mode: mode,
          actions: ConversationActions(), composerActions: actions,
          updateTerminal: { _, _ in log.add("update-terminal") },
          terminal: { _ in
            log.add("make-terminal")
            let label = NSTextField(labelWithString: "Live terminal")
            return label
          })
      }

      let initial = makeScreen()
      let view = initial.makeView(in: NativeViewContext())
      let screen = OffscreenWindow(view, width: 720, height: 520)
      defer { screen.close() }
      #expect(log.entries.isEmpty)

      mode.value = .terminal
      makeScreen().update(view, in: NativeViewContext())
      screen.settle()
      #expect(log.entries == ["make-terminal"])
      #expect(try screen.shows("Live terminal"))

      makeScreen().update(view, in: NativeViewContext())
      screen.settle()
      #expect(log.entries == ["make-terminal", "update-terminal"])

      mode.value = .chat
      makeScreen().update(view, in: NativeViewContext())
      screen.settle()
      #expect(try !screen.shows("Live terminal"))

      makeScreen().sendCommand()
      #expect(log.entries.last == "send")
      composer.queue = [QueuedMessage(id: "q1", text: "Queued")]
      composer.submitWithCommandReturn = false
      actions.extras.queueDraft = { log.add("queue-draft") }
      actions.extras.history.sendAllQueued = { log.add("send-all") }
      makeScreen().sendCommand()
      #expect(Array(log.entries.suffix(2)) == ["queue-draft", "send-all"])

      var summary = try #require(PreviewData.sessions.first)
      summary.isArchived = false
      state.summary = summary
      state.header.settings?.parentId = nil
      state.header.settings?.sideChatSourceId = nil
      var extras = ConversationExtras()
      extras.sessionActions.addNestedAgent = { log.add("nested:\($0.id)") }
      func chrome(_ state: ConversationViewState, shared: Bool = false) -> SessionChrome {
        var extra = extras
        extra.menuContext.isShared = shared
        return SessionChrome(
          state: state, extras: extra, actions: ConversationActions(), mode: .constant(.chat),
          showsInspector: .constant(false), inspectorTab: .constant(.files), fork: .constant(nil))
      }
      let add = try #require(chrome(state).addNestedAgentCommand)
      add()
      #expect(log.entries.last == "nested:\(summary.id)")
      #expect(chrome(state, shared: true).addNestedAgentCommand == nil)
      var archived = state
      archived.summary?.isArchived = true
      #expect(chrome(archived).addNestedAgentCommand == nil)
      var child = state
      child.header.settings?.parentId = "parent-1"
      #expect(chrome(child).addNestedAgentCommand == nil)
    }
  }
#endif

@Suite("Session overview", .serialized)
@MainActor
struct SessionOverviewTests {
  private func usage(
    cost: String? = "$0.05", models: String? = "dear\t$0.05\nfree\t", tokens: String? = "12400"
  ) -> EventSection {
    var details: [DetailSection] = []
    if let cost {
      details.append(DetailSection(id: "overview_cost", title: "Session cost", text: cost))
    }
    if let models {
      details.append(DetailSection(id: "overview_models", title: "Cost by model", text: models))
    }
    if let tokens {
      details.append(DetailSection(id: "overview_tokens", title: "Tokens", text: tokens))
    }
    return EventSection(id: "usage", title: "Usage", summary: "", details: details)
  }

  @Test("the overview reads cost, models, tokens, workspace counts and agent cost rows")
  func readingAndRows() {
    let overview = SessionOverviewReading(usage())
    #expect(overview.cost == "$0.05" && overview.tokens == 12_400)
    #expect(overview.models.map(\.model) == ["dear", "free"])
    #expect(SessionOverviewReading.tokens(12_400) == "12.4K")

    let changes = ChangesList(
      files: [ChangedFile(path: "notes", status: .modified, linesAdded: 2)],
      totals: ChangeTotals(modified: 1, linesAdded: 2, linesRemoved: 0))
    let child = EventSection(id: "child-row", title: "Reviewer", summary: "", sessionId: "child")
    let rows = SessionOverviewRow.rows(
      usage: overview, changes: changes, children: [child],
      tags: ["child": "~$0.02"], failure: "Offline")
    #expect(
      rows.map(\.id) == [
        .cost, .model("dear"), .model("free"), .tokens, .files, .lines, .agents,
        .agent("child-row"), .failure,
      ])
    #expect(rows.first { $0.id == .agent("child-row") }?.spokenValue == "Estimated cost ~$0.02")
  }

  @Test("Overview rows handle missing usage, uncounted file changes, diff lines, and help metadata")
  func overviewChangesAndEmptyUsage() {
    let empty = SessionOverviewReading(nil)
    let withoutLineCounts = ChangesList(
      files: [ChangedFile(path: "image.png", status: .created)],
      totals: ChangeTotals(created: 1, linesAdded: 0, linesRemoved: 0))
    let minimal = SessionOverviewRow.rows(
      usage: empty, changes: withoutLineCounts, children: [], tags: [:], failure: nil)
    #expect(minimal.map(\.id) == [.cost, .files])
    #expect(minimal[0].value == "Unavailable" && minimal[0].accessibilityID == "session-overview-cost")
    #expect(minimal[1].accessibilityID == "session-overview-files")

    let withLines = ChangesList(
      files: [ChangedFile(path: "a.swift", status: .modified, linesAdded: 12, linesRemoved: 4)],
      totals: ChangeTotals(modified: 1, linesAdded: 12, linesRemoved: 4))
    let child = EventSection(id: "child-1", title: "Fixer", summary: "", sessionId: "c1")
    let rows = SessionOverviewRow.rows(
      usage: empty, changes: withLines, children: [child], tags: ["c1": "$0.14"], failure: nil)
    let lines = rows.first { $0.id == .lines }
    #expect(lines?.accessibilityID == "session-overview-lines")
    #expect(lines?.spokenValue == "+12, \u{2212}4")
    let agent = rows.first { $0.id == .agent("child-1") }
    #expect(agent?.accessibilityID == "subagent-cost" && agent?.help == "Cost")
    #expect(agent?.spokenValue == "Cost $0.14")
  }

  #if os(macOS)
    @Test("The overview keeps a visible agent and its cost cell through live updates and prepends")
    func nativeOverviewUpdates() throws {
      let native = SessionOverviewListView(frame: .zero)
      let screen = OffscreenWindow(native, width: 300, height: 240)
      defer { screen.close() }
      var rows = (0..<90).map {
        SessionOverviewRow(id: .agent("child-\($0)"), title: "Agent \($0)", value: "$0.01")
      }
      native.show(rows, environment: NativeViewContext())
      screen.settle()
      let scroll = try #require(native.list.scrollView)
      let table = native.list.tableView
      let clip = scroll.contentView
      clip.scroll(to: CGPoint(x: 0, y: table.rect(ofRow: 40).minY + 5))
      scroll.reflectScrolledClipView(clip)
      screen.settle()
      let cell = try #require(table.view(atColumn: 0, row: 40, makeIfNecessary: true))
      rows[40].value = "~$0.05"
      native.show(rows, environment: NativeViewContext())
      #expect(table.view(atColumn: 0, row: 40, makeIfNecessary: false) === cell)
      #expect(cell.accessibilityValue() as? String == "Estimated cost ~$0.05")
      rows.insert(SessionOverviewRow(id: .tokens, title: "Tokens", value: "42"), at: 0)
      native.show(rows, environment: NativeViewContext())
      screen.settle()
      #expect(abs(clip.bounds.minY - table.rect(ofRow: 41).minY - 5) < 1)
    }

    @Test("The cost chip opens the overview popover and a wide session docks it unless workspace is open")
    func overviewPopoverAndWideDock() async throws {
      var state = PreviewData.conversation
      state.sections = [usage()]
      let session = transcriptScreen(
        { context in
          var context = context
          context.offersSessionOverview = true
          return SessionCostChip(state: state, costs: nil).makeView(in: context)
        }, width: 200, height: 60)
      defer { session.close() }
      try session.clickControl(at: 0)
      await session.settleTasks()
      let table = try #require(
        session.popoverViews.compactMap { $0 as? NSTableView }.first {
          $0.accessibilityIdentifier() == "session-overview-table"
        })
      #expect(table.numberOfRows == 4)

      let suite = "overview-\(UUID().uuidString)"
      let defaults = try #require(UserDefaults(suiteName: suite))
      defer { defaults.removePersistentDomain(forName: suite) }
      let wide = OffscreenWindow(
        overviewWindow(NSView(), defaults: defaults, inspector: false, offered: true),
        width: 1_280, height: 540)
      defer { wide.close() }
      await wide.settleTasks()
      #expect(try wide.shows("Session overview"))
      let withWorkspace = OffscreenWindow(
        overviewWindow(NSView(), defaults: defaults, inspector: true, offered: true),
        width: 1_280, height: 540)
      defer { withWorkspace.close() }
      await withWorkspace.settleTasks()
      #expect(try !withWorkspace.shows("Session overview"))
    }

    @Test("The cost chip hides when session overview is disabled and toggles docked state when docked")
    func costChipHiddenAndDockedToggle() throws {
      var state = PreviewData.conversation
      state.sections = [usage()]
      let hiddenChip = SessionCostChip(state: state, costs: nil).makeView(in: NativeViewContext())
      #expect(hiddenChip.isHidden)

      let docked = NativeValue.local(false)
      let screen = transcriptScreen(
        { context in
          var values = context
          values.offersSessionOverview = true
          return SessionCostChip(state: state, costs: nil, docked: docked).makeView(in: values)
        }, width: 200, height: 60)
      defer { screen.close() }
      try screen.clickControl(at: 0)
      #expect(docked.value && screen.popoverViews.isEmpty)
      try screen.clickControl(at: 0)
      #expect(!docked.value)
    }
  #elseif os(iOS)
    @Test("Live mobile costs update in place and preserve scroll position after insertion")
    func mobileLiveCosts() async throws {
      let agents = (0..<100).map {
        SessionOverviewRow(id: .agent("child-\($0)"), title: "Agent \($0)", value: "~$0.10")
      }
      var rows =
        [
          SessionOverviewRow(id: .cost, title: "Session cost", value: "$12"),
          SessionOverviewRow(id: .agents, title: "Sub-agents"),
        ] + agents
      let host = MobileSessionOverviewTable(rows: rows).makeView()
      let screen = try InProcessWindow(view: host, width: 300, height: 360)
      defer { screen.close() }
      await screen.settle()
      let table = try #require(screen.views(UITableView.self).first)
      let target = IndexPath(row: 60, section: 1)
      table.setContentOffset(CGPoint(x: 0, y: table.rectForRow(at: target).minY + 3), animated: false)
      await screen.settle()
      let cell = try #require(table.cellForRow(at: target))
      let parked = table.contentOffset.y
      rows[62].value = "$0.28"
      host.apply(MobileSessionOverviewTable(rows: rows), in: .init())
      await screen.settle()
      #expect(table.cellForRow(at: target) === cell && cell.accessibilityValue == "Cost $0.28")
      #expect(abs(table.contentOffset.y - parked) < 1)
      rows.insert(.init(id: .model("example"), title: "Example model", value: "$0.15"), at: 1)
      host.apply(MobileSessionOverviewTable(rows: rows), in: .init())
      await screen.settle()
      #expect(abs(table.rectForRow(at: target).minY + 3 - table.contentOffset.y) < 2)
    }

    @Test("Mobile overview loads sub-agent cost tags asynchronously and surfaces read failures")
    func mobileOverviewAgentCostsAndFailure() async throws {
      var state = PreviewData.conversation
      state.sections = [
        usage(),
        EventSection(id: "child-1", title: "Sub-agent", summary: "", sessionId: "child-session"),
      ]
      let costs = AgentCostSource { .success(["child-session": "~$0.04"]) }
      let view = SessionOverviewView(state: state, costs: costs, close: {}).makeView(in: .init())
      let screen = try InProcessWindow(view: view, width: 320, height: 420)
      defer { screen.close() }
      await screen.settle(.milliseconds(200))
      let table = try #require(screen.views(UITableView.self).first)
      let agentCell = try #require(table.cellForRow(at: IndexPath(row: 0, section: 1)))
      #expect(agentCell.accessibilityValue == "Estimated cost ~$0.04")

      let failing = AgentCostSource { .failure(LogReadFailure(message: "Timeout")) }
      let failedView = SessionOverviewView(state: state, costs: failing, close: {}).makeView(
        in: .init())
      let failedScreen = try InProcessWindow(view: failedView, width: 320, height: 420)
      defer { failedScreen.close() }
      await failedScreen.settle(.milliseconds(200))
      let failedTable = try #require(failedScreen.views(UITableView.self).first)
      #expect(failedTable.numberOfRows(inSection: 1) == 2)
    }
  #endif
}

@MainActor
@Suite("Execution stream logs, failures and user prompts")
struct ExecutionLogAndPromptTests {
  private func event(_ index: UInt64) -> ExecutionStreamEvent {
    ExecutionStreamEvent(
      index: index, receivedAt: Date(timeIntervalSince1970: 0), compact: "{}", pretty: "{}")
  }

  @Test("newer execution events follow, restarts replace, only last 500 stay, and times include ms")
  func executionStreamLog() {
    let shown = [event(0), event(1)]
    #expect(ExecutionStreamLogView.merged(shown, [event(2)]).map(\.index) == [0, 1, 2])
    #expect(ExecutionStreamLogView.merged(shown, [event(0)]).map(\.index) == [0])
    let kept = ExecutionStreamLogView.merged([], (0..<600).map { event(UInt64($0)) })
    #expect(kept.count == ExecutionStreamLogView.limit && kept.first?.index == 100)
    let time = ExecutionStreamLogView.time(Date(timeIntervalSince1970: 1_793_502_799.5))
    #expect(time.wholeMatch(of: /\d{2}:\d{2}:\d{2}\.\d{3}/) != nil && time.hasSuffix(":19.500"))
  }

  @Test("failures deduplicate across turn failure, session error and error rows, and map fork labels")
  func failuresAndForkLabels() {
    func state(failure: String? = nil, error: String? = nil, rowSaying: String? = nil)
      -> ConversationViewState
    {
      var header = PreviewData.header
      header.failureMessage = failure
      let rows = rowSaying.map { summary in
        [PreviewData.activity("failed", .error, title: "Provider error", summary: summary, isFailure: true)]
      }
      return ConversationViewState(header: header, rows: rows ?? [], errorMessage: error)
    }
    let same = TranscriptFailures(state(failure: "boom", error: "boom"))
    #expect(same.turnFailure == "boom" && same.sessionError == nil)
    #expect(TranscriptFailures(state(failure: "boom", error: "boom", rowSaying: "boom")).turnFailure == nil)
    let both = TranscriptFailures(state(failure: "turn", error: "session", rowSaying: "row"))
    #expect(both.turnFailure == "turn" && both.sessionError == "session")
    #expect(ErrorRowView.forkLabel(code: "workspace_missing") == "Continue in Another Directory\u{2026}")
    #expect(ErrorRowView.forkLabel(code: "rate_limit_exceeded") == nil)
  }

  @Test("user prompts parse mention chips, collapse past 12k chars, split quotes and question replies")
  func userPrompts() throws {
    let text = "Fix this\n[Attached: src/main.rs:3-9]\n[Attached file: docs/]\n[Attached: /tmp/upload.png]\n"
    let prompt = UserPrompt.parse(text)
    #expect(prompt.text == "Fix this")
    #expect(
      prompt.mentions == [
        UserPrompt.Mention(path: "src/main.rs:3-9", isFolder: false),
        UserPrompt.Mention(path: "docs", isFolder: true),
      ])
    #expect(UserPrompt.collapsed(String(repeating: "a", count: 12_000)) == nil)
    #expect(UserPrompt.collapsed(String(repeating: "b", count: 12_001))?.count == 12_000)

    let quoted = "Before\n\n> first\n>\n> second\n\nReply\n```\n> code\n```"
    #expect(UserPrompt.runs(quoted).map(\.isQuote) == [false, true, false])

    let replies = [QuestionReply(question: "Color?", answer: "Blue"), QuestionReply(answer: "**Large**")]
    let source = try #require(QuestionReplyMarkdown.text(replies))
    #expect(QuestionReplyMarkdown.replies(in: source) == replies)
    let blocks = MarkdownParser.parse(source)
    guard case .paragraph(let quote) = blocks.first else {
      Issue.record("expected quoted question")
      return
    }
    #expect(quote.isQuestionReplyQuote && String(quote.characters) == "\u{21AA} Re: Color?")

    let shared = BrowserTargetState(
      choice: .remote, localUnavailableReason: BrowserTargetState.ownerOnly)
    #expect(!shared.allows(.local) && shared.allows(.remote) && shared.allows(.auto))
  }
}
