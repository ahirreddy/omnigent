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

@Suite("Server settings panes and archive grouping")
struct ServerSettingsPaneLogicTests {
  private var calendar: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
    return calendar
  }

  private func session(_ id: String, daysAgo: Double, from now: Date) -> OmnigentUIComponents.SessionSummary {
    var session = PreviewData.sessions[0]
    session.id = id
    session.updatedAt = Int64(now.timeIntervalSince1970 - daysAgo * 86_400)
    return session
  }

  @Test("Archived sessions group by recency without duplicate labels and expire only owned old rows")
  func archivedGroupsAndRetention() {
    let now = Date(timeIntervalSince1970: 1_793_880_000)  // 2026-11-04 14:40 UTC
    let stamp = Int64(now.timeIntervalSince1970)
    let sessions = [
      session("today-1", daysAgo: 0.1, from: now), session("old", daysAgo: 90, from: now),
      session("today-2", daysAgo: 0.2, from: now), session("yesterday", daysAgo: 1, from: now),
      session("week", daysAgo: 3, from: now), session("month", daysAgo: 20, from: now),
    ]
    let groups = ArchivedGroup.groups(sessions, now: now, calendar: calendar)
    let labels = groups.map(\.label)
    #expect(Set(labels).count == labels.count)
    #expect(groups.first { $0.label == "Today" }?.sessions.map(\.id) == ["today-1", "today-2"])
    #expect(groups.first { $0.label == "Yesterday" }?.sessions.map(\.id) == ["yesterday"])
    #expect(groups.first { $0.label == "Previous 7 days" }?.sessions.map(\.id) == ["week"])
    #expect(groups.first { $0.label == "Previous 30 days" }?.sessions.map(\.id) == ["month"])
    #expect(groups.count == 5)

    let info = [
      "old": ArchivedSessionInfo(archivedAt: stamp - 40 * 86_400, canDelete: true),
      "month": ArchivedSessionInfo(archivedAt: stamp - 40 * 86_400, canDelete: false),
      "today-1": ArchivedSessionInfo(archivedAt: stamp - 2 * 86_400, canDelete: true),
    ]
    #expect(ArchivedRetention.expired(sessions, info: info, days: 30, now: now) == ["old"])
    #expect(ArchivedRetention.expired(sessions, info: info, days: nil, now: now).isEmpty)
    #expect(ArchivedRetention.expired(sessions, info: info, days: Int.max, now: now).isEmpty)
    #expect(ArchivedRetention.days("30") == 30)
    #expect(ArchivedRetention.days("0") == nil && ArchivedRetention.days("-7") == nil)
  }

  @Test("Admin panes are grouped apart from the rest")
  func adminPanes() {
    #expect(
      ServerSettingsPane.allCases.filter(\.isAdmin) == [
        .adminGeneral, .members, .policies, .sharing,
      ])
  }
}

#if os(macOS)
  extension OffscreenWindow {
    fileprivate var archiveButtonFrames: [CGRect] {
      buttonFrames { view in unsafe view is NSButton && view.superview is MacArchiveSessionCell }
    }
  }

  @Suite("Server settings window", .serialized)
  @MainActor
  struct SettingsServerViewTests {
    private let log = ActionLog()
    private let server = EditedValue<String?>("one")
    private let pane = EditedValue<ServerSettingsPane?>(nil)

    private var actions: ServerSettingsActions {
      var actions = ServerSettingsActions()
      let log = log
      actions.load = { log.record("load \($0.rawValue)") }
      actions.setHarnessEnabled = { log.record("harness \($0.id) \($1)") }
      return actions
    }

    private func state(
      panes: [ServerSettingsPane] = ServerSettingsPane.allCases
    ) -> ServerSettingsViewState {
      var state = ServerSettingsViewState(
        servers: [
          ServerChoice(id: "one", name: "One", url: "https://one.test"),
          ServerChoice(id: "two", name: "Two", url: "https://two.test"),
        ],
        panes: panes)
      state.harnesses = [
        ServerHarness(id: "codex", name: "Codex", harness: "codex", isEnabled: true, note: "Set up")
      ]
      return state
    }

    private func screen(
      _ state: ServerSettingsViewState, actions: ServerSettingsActions? = nil,
      hosted: @escaping @MainActor (ServerSettingsPane) -> NSView? = { _ in nil }
    ) -> OffscreenWindow<NSView> {
      SystemSideEffects.reset()
      let server = server
      let pane = pane
      return OffscreenWindow(
        ServerSettingsView(
          state: state, selectedServer: server.binding, selectedPane: pane.binding,
          actions: actions ?? self.actions, hostedPane: hosted
        ).makeView(), width: 900, height: 700)
    }

    @Test("Sidebar lists all panes, switches selection on click, and falls back when unavailable")
    func sidebarAndFallback() async throws {
      SystemSideEffects.reset()
      let server = server
      let screen = OffscreenWindow(
        ServerSettingsView(state: state(), selectedServer: server.binding, actions: actions)
          .makeView(),
        width: 900, height: 700)
      defer { screen.close() }
      try await screen.letTasksRun()
      let shown = try screen.shownText()
      #expect(shown.contains("Admin") && shown.contains("Customize"))
      for item in ServerSettingsPane.allCases {
        #expect(shown.contains(item.title), "\(item)")
      }
      #expect(log.entries == ["load account"])

      let list = try #require(screen.list)
      let row = try (0..<list.numberOfRows).first { row in
        guard let view = list.rowView(atRow: row, makeIfNecessary: false) else { return false }
        return try screen.shownText(under: view).contains(ServerSettingsPane.mcp.title)
      }
      try screen.click(try screen.center(ofRow: try #require(row)))
      for _ in 0..<40 where log.entries.count < 2 { try await screen.letTasksRun() }
      #expect(try screen.shows("No MCP services."))
      #expect(log.entries == ["load account", "load mcp"])

      pane.value = .members
      let restricted = self.screen(state(panes: [.git, .mcp]))
      defer { restricted.close() }
      try await restricted.letTasksRun()
      #expect(log.entries.last == "load git")
      #expect(try !restricted.shows("Admin"))
    }

    @Test("Server picker reloads the current pane, and empty panes prompt to sign in")
    func serverPickerAndEmpty() async throws {
      pane.value = .git
      let screen = screen(state())
      defer { screen.close() }
      try await screen.letTasksRun()
      #expect(log.entries == ["load git"])
      let picker = try #require(
        screen.allViews.compactMap { $0 as? NSPopUpButton }.first {
          $0.accessibilityIdentifier() == "server-settings-picker"
        })
      try screen.choose("Two", inPopUp: picker)
      #expect(server.value == "two")
      try await screen.letTasksRun()
      #expect(log.entries == ["load git", "load git"])

      let empty = self.screen(state(panes: []))
      defer { empty.close() }
      try await empty.letTasksRun()
      #expect(try empty.shows("Sign in to a server to see its settings."))
      #expect(log.entries.count == 2)
    }

    @Test("Title instructions report character limits and load failures with retry")
    func titleInstructions() async throws {
      pane.value = .sessions
      var state = state(panes: [.sessions])
      state.titleInstructions = .ready(saved: "Use French.", maxChars: 4000)
      var actions = actions
      actions.saveTitleInstructions = { _ in true }
      let ready = screen(state, actions: actions)
      try await ready.letTasksRun()
      #expect(try ready.shows("11 / 4000 characters"))
      #expect(try ready.shows("Clear"))
      ready.close()

      state.titleInstructions = .ready(saved: "Too long", maxChars: 3)
      let long = screen(state, actions: actions)
      try await long.letTasksRun()
      #expect(try long.shows("8 / 3 characters \u{2014} shorten to save"))
      long.close()

      state.titleInstructions = .failed
      let failed = screen(state)
      defer { failed.close() }
      try await failed.letTasksRun()
      #expect(try failed.shows("Couldn't load your title instructions."))
      #expect(try failed.shows("Retry"))
    }

    @Test("Harnesses toggle sends updates, saving blocks edits, errors overlay, and hosted panes replace built-in ones")
    func paneStatesAndOverrides() throws {
      pane.value = .harnesses
      let live = screen(state())
      defer { live.close() }
      #expect(try live.shows("Set up"))
      try live.click(try #require(live.switches.first))
      #expect(log.entries.contains("harness codex false"))

      var savingState = state(panes: [.harnesses])
      savingState.isSaving = true
      let saving = screen(savingState)
      defer { saving.close() }
      try saving.click(try #require(saving.switches.first))
      #expect(log.entries.filter { $0.hasPrefix("harness") }.count == 1)

      pane.value = .git
      var errored = state(panes: [.git])
      errored.errorMessage = "The server is unreachable"
      let errorScreen = screen(errored)
      defer { errorScreen.close() }
      #expect(try errorScreen.shows("The server is unreachable"))
      #expect(try errorScreen.shows("Worktrees"))

      let hosted = screen(state()) { pane in
        pane == .git ? NSTextField(labelWithString: "Host's own Git") : nil
      }
      defer { hosted.close() }
      #expect(try hosted.shows("Host's own Git"))
      #expect(try !hosted.shows("Worktrees"))
    }
  }

  @Suite("Server members, policies, services and sharing", .serialized)
  @MainActor
  struct SettingsAdminPanesTests {
    private let log = ActionLog()
    private let store: UserDefaults

    init() throws {
      store = try #require(UserDefaults(suiteName: "settings-admin-\(UUID())"))
    }

    @Test("Members remove confirms, password reset copies once, and invite sends admin choice")
    func membersFlow() async throws {
      var actions = ServerSettingsActions()
      let log = log
      actions.resetPassword = {
        log.record("reset \($0.id)")
        return "new-secret"
      }
      actions.removeMember = { log.record("remove \($0.id)") }
      actions.invite = {
        log.record("invite admin=\($0)")
        return MemberInviteLink(url: "https://x.dev/register/abc", expiresAt: nil)
      }
      let now = Date(timeIntervalSince1970: 1_700_000_000)
      let member = ServerMemberRecord(
        id: "ada", isAdmin: true, createdAt: nil, lastLoginAt: Int64(now.timeIntervalSince1970),
        hasPassword: true)
      let screen = settingsForm(store: store) {
        MembersPane(members: [member], now: now, actions: actions)
      }
      defer { screen.close() }
      let menu = try #require(
        screen.allViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == "settings.member-actions"
        })
      SystemSideEffects.answer(alert: .alertFirstButtonReturn)
      try screen.choose("Remove\u{2026}", inPopUp: menu)
      #expect(SystemSideEffects.record.alertMessages == ["Remove ada?"])
      #expect(log.entries.isEmpty)
      SystemSideEffects.answer(alert: .alertSecondButtonReturn)
      try screen.choose("Remove\u{2026}", inPopUp: menu)
      #expect(log.entries == ["remove ada"])

      SystemSideEffects.answer(alert: .alertSecondButtonReturn)
      try screen.choose("Reset Password\u{2026}", inPopUp: menu)
      try await screen.letTasksRun()
      #expect(log.entries == ["remove ada", "reset ada"])
      #expect(SystemSideEffects.pasteboard.string(forType: .string) == "new-secret")

      let inviteScreen = settingsForm(store: store) {
        MembersPane(members: [], actions: actions)
      }
      defer { inviteScreen.close() }
      try inviteScreen.clickControl(at: 0)
      try #require(MainLoop.settle(until: { inviteScreen.window.attachedSheet != nil }))
      try inviteScreen.clickButton(at: 0)
      try inviteScreen.clickButton(at: 2)
      try await inviteScreen.letTasksRun()
      #expect(log.entries.last == "invite admin=true")
      #expect(try inviteScreen.shows("https://x.dev/register/abc"))
      try inviteScreen.clickButton(at: 0)
      #expect(SystemSideEffects.pasteboard.string(forType: .string) == "https://x.dev/register/abc")
      try inviteScreen.clickButton(at: 1)
      #expect(MainLoop.settle(until: { inviteScreen.window.attachedSheet == nil }))
    }

    @Test("Policies toggle, confirm delete, respect managed rows, and add from template parameters")
    func policiesFlow() async throws {
      var actions = ServerSettingsActions()
      let log = log
      actions.setPolicyEnabled = { log.record("enabled \($0.stableID) \($1)") }
      actions.deletePolicy = { log.record("delete \($0.stableID)") }
      actions.addPolicy = { template, name, values in
        let sorted = values.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
        log.record("add \(template.id) [\(name)] \(sorted)")
        return true
      }

      SystemSideEffects.reset()
      let host = NativeSlot(frame: .zero)
      let rows = [
        ServerSettingRow(id: "p1", name: "One", detail: "First"),
        ServerSettingRow(id: "p2", name: "Managed", isReadOnly: true),
      ]
      host.content = PoliciesPane(policies: rows, actions: actions).makeView(
        in: NativeViewContext(view: host))
      let listScreen = OffscreenWindow(host, width: 800, height: 600)
      defer { listScreen.close() }
      let toggles = listScreen.allViews.compactMap { $0 as? NSSwitch }
      try listScreen.click(try #require(toggles.first { $0.accessibilityLabel() == "One" }))
      try listScreen.click(try #require(toggles.first { $0.accessibilityLabel() == "Managed" }))
      #expect(log.entries == ["enabled p1 false"])
      let delete = try #require(
        listScreen.allViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityLabel() == "Delete One"
        })
      SystemSideEffects.answer(alert: .alertFirstButtonReturn)
      try listScreen.click(delete)
      #expect(log.entries.count == 1)
      SystemSideEffects.answer(alert: .alertSecondButtonReturn)
      try listScreen.click(delete)
      #expect(log.entries.last == "delete p1")

      typealias Param = PolicyTemplate.Param
      let template = PolicyTemplate(
        id: "kinds", name: "Budget", detail: "Limits spend", suggestedName: "budget-1",
        params: [
          Param(id: "flag", kind: .boolean, detail: "A switch", defaultValue: "false"),
          Param(id: "pick", kind: .choice, defaultValue: "", options: ["x", "y"]),
          Param(id: "many", kind: .multiChoice, defaultValue: "", options: ["m", "n"]),
          Param(id: "list", kind: .list, defaultValue: ""),
          Param(id: "object", kind: .object, defaultValue: ""),
        ])
      let addScreen = settingsForm(store: store) {
        PoliciesPane(policies: [], templates: [template], actions: actions)
      }
      defer { addScreen.close() }
      try addScreen.clickControl(at: 0)
      try #require(MainLoop.settle(until: { addScreen.window.attachedSheet != nil }))
      try addScreen.clickButton(at: 0)
      addScreen.settle(0.2)
      let name = try #require(addScreen.textFields.first)
      try addScreen.replaceText(in: name, with: "   ")
      #expect(addScreen.buttonFrames.count == 2, "blank name disables Add")
      try addScreen.replaceText(in: name, with: " kept ")
      let sheetToggles = addScreen.switches
      try addScreen.set(sheetToggles[0], isOn: true)
      try addScreen.set(sheetToggles[1], isOn: true)
      try addScreen.choose("y", inPopUp: try #require(addScreen.popUps.first))
      try addScreen.replaceText(
        in: try #require(addScreen.textFields.first { $0.placeholderString == "JSON object" }),
        with: #"{"k":1}"#)
      try addScreen.replaceText(
        in: try #require(addScreen.textFields.first { $0.placeholderString == "Comma-separated" }),
        with: "a, b")
      try addScreen.clickButton(at: 2)
      try await addScreen.letTasksRun()
      #expect(MainLoop.settle(until: { addScreen.window.attachedSheet == nil }))
      let sent = try #require(log.entries.last)
      #expect(sent.contains("[kept]") && sent.contains("flag=true") && sent.contains("pick=y"))
      #expect(sent.contains("many=m") && sent.contains(#""list=a, b""#))
    }

    @Test("MCP services validate tokens, test, disconnect, and integrations open browser or disconnect")
    func servicesAndIntegrations() async throws {
      let connects = EditedValue(false)
      var actions = ServerSettingsActions()
      let log = log
      actions.connectMCP = {
        log.record("connect \($0.id) [\($1)]")
        return connects.value
      }
      actions.disconnectMCP = { log.record("disconnect \($0.id)") }
      actions.testMCP = {
        log.record("test \($0.id)")
        return "3 tools OK"
      }
      actions.openInBrowser = { log.record("browser \($0.rawValue)") }
      actions.disconnectProvider = { log.record("provider-off \($0.id)") }

      let tokenService = MCPServiceRow(id: "docs", name: "Docs", isConnected: false, acceptsToken: true)
      let tokenScreen = settingsForm(store: store) {
        MCPPane(services: [tokenService], actions: actions, errorMessage: "Bad token")
      }
      defer { tokenScreen.close() }
      try tokenScreen.clickControl(at: 0)
      try #require(MainLoop.settle(until: { tokenScreen.window.attachedSheet != nil }))
      #expect(tokenScreen.buttonFrames.count == 1, "Connect disabled until token entered")
      let field = try #require(tokenScreen.secureFields.first)
      try tokenScreen.replaceText(in: field, with: " bad ")
      try tokenScreen.clickButton(at: 1)
      try await tokenScreen.letTasksRun()
      #expect(tokenScreen.window.attachedSheet != nil)
      #expect(try tokenScreen.shows("Bad token"))
      connects.value = true
      try tokenScreen.replaceText(in: field, with: " secret ")
      #expect(try !tokenScreen.shows("Bad token"))
      try tokenScreen.clickButton(at: 1)
      try await tokenScreen.letTasksRun()
      #expect(MainLoop.settle(until: { tokenScreen.window.attachedSheet == nil }))
      #expect(log.entries == ["connect docs [bad]", "connect docs [secret]"])

      let connected = MCPServiceRow(
        id: "docs", name: "Docs", detail: "The docs", isConnected: true, tools: ["a"],
        canDisconnect: true)
      let connectedScreen = settingsForm(store: store) {
        MCPPane(services: [connected], actions: actions)
      }
      defer { connectedScreen.close() }
      try connectedScreen.clickControl(at: 0)
      try await connectedScreen.letTasksRun()
      #expect(try connectedScreen.shows("3 tools OK"))
      try connectedScreen.clickControl(at: 1)
      #expect(try !connectedScreen.shows("3 tools OK"))

      let providers = [
        ProviderConnectionRow(id: "gh", name: "GitHub", isConnected: true, account: "ada"),
        ProviderConnectionRow(id: "cloud", name: "Acme Cloud", isConnected: false),
      ]
      let providerScreen = settingsForm(store: store) {
        IntegrationsPane(connections: providers, actions: actions)
      }
      defer { providerScreen.close() }
      try providerScreen.clickControl(at: 0)
      try providerScreen.clickControl(at: 1)
      #expect(log.entries.suffix(4) == ["test docs", "disconnect docs", "provider-off gh", "browser integrations"])
    }

    @Test("Sharing sends each change and enforces mode, public-access and managed locks")
    func sharingFlow() throws {
      var actions = ServerSettingsActions()
      let log = log
      actions.changeSharing = { log.record("\($0)") }
      func makeSharing(mode: String = "on", isPublic: Bool = true, editable: Bool = true)
        -> SharingViewState
      {
        SharingViewState(
          SharingSettingsRecord(
            mode: mode, modeEditable: editable,
            modeOptions: ["on", "read_only", "restricted_read_only", "off"],
            publicSharing: isPublic, publicSharingEditable: editable, publicMaxLevel: "read",
            publicMaxLevelEditable: editable, publicMaxLevelOptions: ["read", "edit"],
            defaultPublicSessions: "off", defaultPublicSessionsEditable: editable,
            defaultPublicSessionsOptions: ["off", "all"]))
      }

      let live = settingsForm(store: store) {
        SharingPane(sharing: makeSharing(), actions: actions)
      }
      defer { live.close() }
      try live.choose("Off", inPopUp: try #require(live.popUps.first { $0.title == "Anyone can share" }))
      try live.click(try #require(live.switches.first))
      try live.choose("Edit", inPopUp: try #require(live.popUps.first { $0.title == "Read" }))
      try live.choose("All sessions", inPopUp: try #require(live.popUps.first { $0.title == "Off" }))
      #expect(
        log.entries == [
          "\(SharingChange.mode("off"))", "\(SharingChange.publicSharing(false))",
          "\(SharingChange.publicLevel("edit"))", "\(SharingChange.defaultPublic("all"))",
        ])

      let off = settingsForm(store: store) {
        SharingPane(sharing: makeSharing(mode: "off"), actions: actions)
      }
      defer { off.close() }
      let toggle = try #require(off.switches.first)
      #expect(!toggle.isEnabled && (toggle as? NSSwitch)?.state == .off)

      let blocked = settingsForm(store: store) {
        SharingPane(sharing: makeSharing(isPublic: false), actions: actions)
      }
      defer { blocked.close() }
      #expect(blocked.popUps.first { $0.title == "Off" }?.isEnabled == false)

      let managed = settingsForm(store: store) {
        SharingPane(sharing: makeSharing(editable: false), actions: actions)
      }
      defer { managed.close() }
      #expect(try managed.shows("Managed by this deployment"))
      #expect(managed.popUps.allSatisfy { !$0.isEnabled })
    }
  }

  @Suite("Archived sessions pane", .serialized)
  @MainActor
  struct SettingsArchivedPaneTests {
    private let log = ActionLog()
    private let store: UserDefaults
    private let now = Int64(Date.now.timeIntervalSince1970)

    init() throws {
      store = try #require(UserDefaults(suiteName: "settings-archived-\(UUID())"))
    }

    private var actions: ServerSettingsActions {
      var actions = ServerSettingsActions()
      let log = log
      actions.unarchive = { log.record("unarchive \($0.sorted())") }
      actions.delete = { log.record("delete \($0.sorted())") }
      actions.openSession = { log.record("open \($0)") }
      actions.loadMoreArchived = { log.record("more") }
      actions.selectArchiveProject = { log.record("project \($0?.title ?? "All")") }
      return actions
    }

    private func screen(
      sessions: [OmnigentUIComponents.SessionSummary]? = nil, hasMore: Bool = false,
      projects: [SettingChoice] = []
    ) -> OffscreenWindow<NSView> {
      let old = now - 40 * 86_400
      let shown = sessions ?? [
        SessionSummary(
          id: "mine", title: "My session", updatedAt: now, workspace: "repo", agentName: "Codex"),
        SessionSummary(id: "theirs", title: "Their session", updatedAt: now),
      ]
      let info = [
        "mine": ArchivedSessionInfo(projectID: "p1", archivedAt: old, canDelete: true),
        "theirs": ArchivedSessionInfo(projectID: "p2", archivedAt: old, canDelete: false),
      ]
      SystemSideEffects.reset()
      let pane = ArchivedSessionsPane(
        sessions: shown, info: info, projects: projects, hasMore: hasMore, actions: actions)
      let host = NativeSlot(frame: .zero)
      var context = NativeViewContext(view: host)
      context.settingsDefaults = store
      host.content = pane.makeView(in: context)
      return OffscreenWindow(host, width: 800, height: 800)
    }

    private func click<Content>(_ index: Int, _ screen: OffscreenWindow<Content>) throws {
      let frames = screen.archiveButtonFrames
      try #require(frames.indices.contains(index))
      try screen.click(frames[index].center)
    }

    @Test("Row unarchive opens session, delete confirms only owned rows, and bulk selection respects ownership")
    func rowAndBulkActions() throws {
      let screen = screen()
      defer { screen.close() }
      #expect(screen.archiveButtonFrames.count == 6, "only owned row gets delete")
      try click(2, screen)
      #expect(log.entries == ["unarchive [\"mine\"]", "open mine"])

      SystemSideEffects.answer(alert: .alertFirstButtonReturn)
      try click(3, screen)
      #expect(SystemSideEffects.record.alertMessages == ["Delete 1 session?"])
      #expect(log.entries.count == 2)
      SystemSideEffects.answer(alert: .alertSecondButtonReturn)
      try click(3, screen)
      #expect(log.entries.last == "delete [\"mine\"]")

      try click(0, screen)
      #expect(try screen.shows("2 selected"))
      SystemSideEffects.answer(alert: .alertSecondButtonReturn)
      try click(2, screen)
      #expect(log.entries.last == "delete [\"mine\"]")
      #expect(try screen.shows("1 selected"), "unowned row stays selected")
      try click(1, screen)
      #expect(log.entries.last == "unarchive [\"theirs\"]")
      #expect(try screen.shows("Select all"))
    }

    @Test("Retention marks and deletes expired owned sessions, and project filter restricts bulk actions")
    func retentionAndProjectFilter() throws {
      let projects = [
        SettingChoice(id: "p1", title: "One"), SettingChoice(id: "p2", title: "Two"),
      ]
      let screen = screen(hasMore: true, projects: projects)
      defer { screen.close() }
      try screen.choose("After 30 days", inPopUp: try #require(screen.popUps.first))
      #expect(store.string(forKey: ArchivedRetention.key) == "30")
      #expect(try screen.shows("1 session on loaded pages past the 30-day retention"))
      SystemSideEffects.answer(alert: .alertSecondButtonReturn)
      try click(0, screen)
      #expect(log.entries == ["delete [\"mine\"]"])
      try screen.choose("Never", inPopUp: try #require(screen.popUps.first))
      #expect(store.string(forKey: ArchivedRetention.key) == nil)

      try click(0, screen)
      try screen.choose("Two", inPopUp: try #require(screen.popUps.last))
      #expect(log.entries.last == "project Two")
      #expect(try screen.shows("Their session") && !screen.shows("My session"))
      #expect(try screen.shows("1 selected"))
      try click(1, screen)
      #expect(log.entries.last == "unarchive [\"theirs\"]")

      let emptyPage = self.screen(sessions: [], hasMore: true)
      defer { emptyPage.close() }
      #expect(try emptyPage.shows("No archived sessions on this page."))
      try click(0, emptyPage)
      #expect(log.entries.last == "more")
    }
  }
#endif
