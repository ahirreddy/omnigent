import Foundation
import Testing

@testable import OmnigentUIComponents

#if os(macOS)
  import enum OmnigentCoreFFI.ApprovalRisk
  import enum OmnigentCoreFFI.HarnessReadiness
  import struct OmnigentCoreFFI.CreationAgent
  import struct OmnigentCoreFFI.CreationCatalog
  import struct OmnigentCoreFFI.CreationHost
  import struct OmnigentCoreFFI.CreationSelection
  import struct OmnigentCoreFFI.CreationWorkspace
  import AppKit
  import Observation
  import OmnigentCoreFFI
  import OmnigentPlatform
  import OmnigentViewTesting
  import OmnigentViewTextReading

  @testable import OmnigentUITestSupport
#endif

@Suite("New session cross-platform rules: dot folders and remote host aliases")
@MainActor
struct NewSessionCrossPlatformTests {
  @Test("Dot folders hide from listings and recents unless currently inside a dot folder")
  func dotFolders() {
    func listing(at path: String?) -> FolderListing {
      FolderListing(
        path: path, parent: nil,
        folders: [
          .init(path: "/home/me/.config", name: ".config"),
          .init(path: "/home/me/src", name: "src"),
        ])
    }
    #expect(listing(at: "/home/me").visibleFolders.map(\.name) == ["src"])
    #expect(listing(at: "/home/me/.config").visibleFolders.map(\.name) == [".config", "src"])

    let recents = ["/home/me/src", "/home/me/.claude/worktrees/x"]
    #expect(NewSessionOptions(recentFolders: recents).offeredFolders == ["/home/me/src"])
    #expect(
      NewSessionOptions(folder: "/home/me/.claude/worktrees/x", recentFolders: recents)
        .offeredFolders == recents)
    #expect(FolderListing.isInDotFolder("/a/.b/c") && !FolderListing.isInDotFolder("/a/b.c/d"))
  }

  @Test("Config and SSH host aliases merge, age at ten days, and handle source failures independently")
  func remoteHostAliases() async {
    let now = Date(timeIntervalSince1970: 2_000_000)
    let boundary = now.addingTimeInterval(-864_000)
    let readings = RemoteHostAliasReadings()
    await readings.refresh(
      .init(
        configured: { ["host.ssh", "host_missing.ssh", "host_old.ssh"] },
        sshFiles: { ["host.ssh": boundary, "host_old.ssh": boundary.addingTimeInterval(-1)] }))
    let report = RemoteHostInventory.Status(state: "running", hostname: "host.ssh")
    readings.match(reports: ["selector": report], failures: [:], now: now)
    #expect(readings.byHost["selector"] == RemoteHostAlias(id: "host.ssh", state: .available))
    #expect(readings.matching("OLD") == [RemoteHostAlias(id: "host_old.ssh", state: .archived)])
    readings.match(reports: ["first": report, "second": report], failures: [:], now: now)
    #expect(readings.byHost.isEmpty && readings.unmatched.count == 3)

    let failed = RemoteHostReadings(known: [:])
    await failed.refresh(
      .init(
        tools: [],
        aliases: .init(
          configured: { ["host_missing.ssh"] },
          sshFiles: { throw CocoaError(.fileReadNoPermission) }),
        discover: { throw CocoaError(.fileReadNoPermission) },
        status: { _ in
          Issue.record("Alias-only row should never be probed")
          return .init(state: "")
        }), historical: [])
    #expect(failed.aliases.sshError != nil && failed.aliases.configError == nil)
  }
}

#if os(macOS)
  @MainActor
  private final class NewSessionOptionLog {
    var events: [String] = []
    var worktrees: [NewSessionWorktreeChoice] = []

    var actions: NewSessionOptionActions {
      var actions = NewSessionOptionActions(
        selectFolder: { self.events.append("folder:\($0)") },
        browse: { path in
          self.events.append("browse:\(path ?? "home")")
          return .success(FolderListing(path: path ?? "/home", parent: nil, folders: []))
        },
        selectWorktree: { self.worktrees.append($0) },
        setUpHarness: { self.events.append("setUp") })
      actions.connectHost = { self.events.append("connect") }
      actions.selectProject = { self.events.append("project:\($0 ?? "none")") }
      return actions
    }
  }

  @Suite("New session page, menus and create custom agent", .serialized)
  @MainActor
  struct NewSessionPageAndMenusTests {
    private let log = NewSessionOptionLog()
    private let composerLog = ComposerActionLog()

    private func bar(
      _ options: NewSessionOptions, actions: NewSessionOptionActions? = nil
    ) -> OffscreenWindow<NSView> {
      let screen = OffscreenWindow(
        NewSessionOptionsBar(options: options, actions: actions ?? log.actions).makeView(
          in: .init()), width: 800, height: 600)
      screen.settle()
      return screen
    }

    @Test("Page notices, folder browser, worktree/project pickers, and Connect a Host work end-to-end")
    func noticesWorkspaceAndConnectHost() async throws {
      var needHost = NewSessionOptions()
      needHost.needsHost = true
      let hostBar = bar(needHost)
      defer { hostBar.close() }
      try hostBar.tapButton(0)
      #expect(log.events == ["connect"])

      let harnessBar = bar(NewSessionOptions(harnessNotice: "Codex isn't ready.", setUpName: "Codex"))
      defer { harnessBar.close() }
      try harnessBar.tapButton(0)
      #expect(log.events == ["connect", "setUp"])

      let folderBar = bar(NewSessionOptions(folder: "/src/app", recentFolders: ["/a", "/b"]))
      defer { folderBar.close() }
      try folderBar.choose("/b", in: try folderBar.menu(at: 0))
      #expect(log.events.last == "folder:/b")
      try folderBar.choose("Browse Folders\u{2026}", in: try folderBar.menu(at: 0))
      #expect(await folderBar.waitUntil { log.events.last == "browse:/src/app" })
      await folderBar.settleTasks()
      try folderBar.tapButton(fromEnd: 0)
      #expect(MainLoop.settle(until: { folderBar.window.attachedSheet == nil }))
      #expect(log.events.last == "folder:/src/app")

      let existing = NewSessionWorktreeOption(path: "/w/one", branch: "one")
      var worktreeOptions = NewSessionOptions(
        folder: "/src/app", offersWorktrees: true, worktrees: [existing])
      worktreeOptions.projects = ["Alpha", "Beta"]
      let chips = bar(worktreeOptions)
      defer { chips.close() }
      try chips.choose("one", in: try chips.menu(at: 1))
      #expect(log.worktrees == [.existing(existing)])
      try chips.choose("Beta", in: try chips.menu(at: 2))
      #expect(log.events.last == "project:Beta")

      SystemSideEffects.reset()
      let answers = EditedValue<[String?]>(["Connected", nil])
      let connect = OffscreenWindow(
        ComposerSheetHost { context in
          ConnectHostSheet(
            serverURL: "https://a.test",
            useThisMachine: { answers.value.removeFirst() }, close: {}
          ).makeView(in: context)
        })
      defer { connect.close() }
      #expect(
        try MainLoop.settle(until: { try connect.shows("omni host --server https://a.test") }))
      let thisMac = try #require(
        connect.drawnViews.first { $0.accessibilityIdentifier() == "connect-host-this-machine" })
      try connect.click(thisMac)
      await connect.drainTasks()
      #expect(try connect.shows("Connected"))
    }

    @Test("Start menus pick agent, model, effort, handle Smart Routing/busy state, and edit session name")
    func startMenusAndName() throws {
      func menus(_ config: ComposerConfiguration) -> OffscreenWindow<NSView> {
        let screen = OffscreenWindow(
          ConfigurationMenu(configuration: config, actions: composerLog.actions, showsAgent: true)
            .makeView(in: NativeViewContext().setting(\.composerLayoutStyle, .card)),
          width: 600, height: 80)
        screen.settle()
        return screen
      }
      func openMenu(_ index: Int, in screen: OffscreenWindow<NSView>) throws -> NSMenu {
        try screen.openMenu(screen.clickPoint(screen.controlFrames[index]))
      }

      let agentScreen = menus(ComposerSamples.codexConfiguration)
      defer { agentScreen.close() }
      try agentScreen.choose("Claude Code", in: try openMenu(0, in: agentScreen))

      let modelScreen = menus(ComposerSamples.codexConfiguration)
      defer { modelScreen.close() }
      try modelScreen.choose("GPT-5.2", in: try openMenu(1, in: modelScreen))

      let effortScreen = menus(ComposerSamples.codexConfiguration)
      defer { effortScreen.close() }
      try effortScreen.choose("Low", in: try openMenu(2, in: effortScreen))
      #expect(composerLog.events == ["agent:agent_claude", "model:gpt-5.2", "effort:low"])

      var busy = ComposerSamples.codexConfiguration
      busy.busyReason = "Wait for the turn to finish."
      let busyScreen = menus(busy)
      defer { busyScreen.close() }
      let busyAgents = try openMenu(0, in: busyScreen)
      #expect(busyAgents.items.first { $0.title == "Claude Code" }?.isEnabled == false)

      var routed = ComposerSamples.codexConfiguration
      routed.smartRouting = .enabled
      let routedScreen = menus(routed)
      defer { routedScreen.close() }
      #expect(try routedScreen.shows(ComposerConfiguration.smartRoutingTitle))

      let typed = EditedValue([String]())
      var nameActions = NewSessionOptionActions()
      nameActions.setName = { typed.value.append($0) }
      var options = NewSessionOptions()
      options.name = "Night"
      let nameBar = OffscreenWindow(
        NewSessionOptionsBar(options: options, actions: nameActions).makeView(in: .init()),
        width: 600, height: 60)
      defer { nameBar.close() }
      let found = nameBar.drawnViews.compactMap { $0 as? NSTextField }.first(where: \.isEditable)
      let field = try #require(found)
      try nameBar.click(field)
      try nameBar.type("!")
      #expect(typed.value.last?.contains("!") == true)
    }

    @Test("Create custom agent sheet saves form fields, switches MCP transports, validates, and guards saving state")
    func createCustomAgentSheet() async throws {
      let saved = EditedValue([AgentForm]())
      let cancels = EditedValue(0)
      let imports = EditedValue(0)
      let harnesses = [
        AgentHarnessOption(id: "claude", label: "Claude Code"),
        AgentHarnessOption(id: "codex", label: "Codex"),
      ]
      func openAgent(
        isSaving: Bool = false, errorMessage: String? = nil,
        problem: @escaping @MainActor (AgentForm) -> String? = { _ in nil },
        canImport: Bool = true
      ) -> OffscreenWindow<NSView> {
        var importBundle: (@MainActor () -> Void)?
        if canImport { importBundle = { imports.value += 1 } }
        let screen = OffscreenWindow(
          ComposerSheetHost { context in
            CreateAgentSheet(
              harnesses: harnesses, title: "Create Custom Agent", saveLabel: "Create",
              notice: nil, isSaving: isSaving, errorMessage: errorMessage, problem: problem,
              save: { saved.value.append($0) },
              importBundle: importBundle,
              cancel: { cancels.value += 1 }
            ).makeView(in: context)
          })
        _ = MainLoop.settle(until: { screen.window.attachedSheet != nil })
        return screen
      }

      let screen = openAgent()
      defer { screen.close() }
      try screen.type("my-agent", intoField: 0)
      try screen.type("Helps out", intoField: 1)
      try screen.type("fast", intoField: 2)
      let instructions = try #require(
        screen.allViews.lazy.compactMap { $0 as? NSTextView }.first { !$0.isFieldEditor })
      _ = screen.activeWindow.makeFirstResponder(instructions)
      try screen.type("Be brief")
      try screen.choose("Codex", in: try screen.menu(at: 0))

      let beforeFields = screen.fields.count
      screen.scrollToEnd()
      try screen.clickElement("create-agent-import")
      #expect(imports.value == 1)

      try screen.clickElement("create-agent-add-mcp")
      await screen.settleTasks()
      screen.scrollToEnd()
      try screen.type("files", intoField: beforeFields)
      try screen.type("npx", intoField: beforeFields + 1)
      try screen.type("-y server", intoField: beforeFields + 2)
      await screen.settleTasks()
      try screen.tapButton(fromEnd: 0)
      let form = try #require(saved.value.first)
      #expect(form.name == "my-agent" && form.harness == "codex" && form.instructions == "Be brief")
      #expect(form.mcpServers.first?.transport == .stdio && form.mcpServers.first?.command == "npx")

      try screen.choose("HTTP", in: try screen.menu(at: 1))
      await screen.settleTasks()
      screen.scrollToEnd()
      try screen.type("https://a.test/mcp", intoField: beforeFields + 1)
      await screen.settleTasks()
      try screen.tapButton(fromEnd: 0)
      #expect(saved.value.last?.mcpServers.first?.transport == .http)
      #expect(saved.value.last?.mcpServers.first?.url == "https://a.test/mcp")

      try screen.clickElement("create-agent-remove-mcp")
      await screen.settleTasks()
      #expect(screen.fields.count == beforeFields)

      // Validation rule displays after typing and blocks Save; server error overrides rule; saving locks everything but Cancel.
      let blocked = openAgent(problem: { _ in "Names need letters" })
      defer { blocked.close() }
      #expect(try !blocked.shows("Names need letters"))
      try blocked.type("!", intoField: 0)
      await blocked.settleTasks()
      #expect(try blocked.shows("Names need letters"))
      let savedBefore = saved.value.count
      try blocked.tapButton(fromEnd: 0)
      #expect(saved.value.count == savedBefore && cancels.value == 1)

      let errored = openAgent(errorMessage: "Name taken", problem: { _ in "Rule" })
      defer { errored.close() }
      #expect(try errored.shows("Name taken") && !errored.shows("Rule"))

      let saving = openAgent(isSaving: true, canImport: false)
      defer { saving.close() }
      try saving.clickEveryButton()
      #expect(saved.value.count == savedBefore && cancels.value == 2)
    }
  }

  @Suite("New session profiles, branches, sandbox repositories and folder browser", .serialized)
  @MainActor
  struct NewSessionProfilesSandboxAndBrowserTests {
    private func profile(_ name: String) -> SandboxProfileOption {
      SandboxProfileOption(id: name, name: name, description: "", revision: "1")
    }

    @Test("Profile picker selects inline options and cancels stale search responses cleanly")
    func profilesAndStaleSearch() async throws {
      let standard = profile("x86")
      let persistent = SandboxProfileOption(
        id: "persistent", name: "Long Running", description: "Keeps running", revision: "7")
      let chosen = EditedValue<SandboxProfileOption?>(nil)
      let inlineScreen = OffscreenWindow(
        SandboxProfilePicker(
          state: SandboxProfilesState(
            profiles: [profile("ARM"), standard, persistent], selected: standard),
          actions: SandboxProfilesActions(select: { chosen.value = $0 })
        ).makeView(in: .init()), width: 380, height: 40)
      defer { inlineScreen.close() }
      inlineScreen.settle()
      let control = try #require(inlineScreen.segmentedControls.first)
      control.selectedSegment = 2
      control.sendAction(control.action, to: control.target)
      #expect(chosen.value == persistent)

      let held = EditedValue<[CheckedContinuation<Result<[SandboxProfileOption], FolderBrowseError>, Never>]>([])
      let late = profile("Late")
      let fresh = profile("Fresh")
      let selected = EditedValue([String]())
      let listScreen = OffscreenWindow(
        SandboxProfileList(
          state: SandboxProfilesState(profiles: [profile("One")]),
          actions: SandboxProfilesActions(
            select: { selected.value.append($0.name) },
            search: { text in
              guard text == "slow" else { return .success([fresh]) }
              return await withCheckedContinuation { held.value.append($0) }
            }),
          close: {}
        ).makeView(in: .init()), width: 320, height: 320)
      defer { listScreen.close() }
      listScreen.settle()
      try listScreen.type("slow", intoField: 0)
      #expect(try await listScreen.eventually { held.value.count == 1 })
      listScreen.fields[0].currentEditor()?.selectAll(nil)
      try listScreen.type("quick", intoField: 0)
      #expect(try await listScreen.eventually { try listScreen.shows("Fresh") })
      try #require(held.value.first).resume(returning: .success([late]))
      await listScreen.drainTasks()
      listScreen.settle(0.05)
      #expect(try listScreen.shows("Fresh") && !listScreen.shows("Late"))
      try listScreen.tapButton(1)
      #expect(selected.value == ["Fresh"])
    }

    @Test("Worktree branch form validates name and sandbox repositories editor manages URLs and GitHub repos")
    func branchFormAndSandboxRepos() async throws {
      let used = EditedValue([NewSessionWorktreeChoice]())
      let branchScreen = OffscreenWindow(
        NewWorktreeBranchForm(
          branch: .local(""), base: .local(""), isValidBranch: { $0.hasPrefix("f") },
          use: { used.value.append($0) }, cancel: {}
        ).makeView(in: .init()), width: 400, height: 200)
      defer { branchScreen.close() }
      branchScreen.settle()
      try branchScreen.type("nope", intoField: 0)
      await branchScreen.drainTasks()
      let submit = try #require(
        branchScreen.allViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == "new-session-use-branch"
        })
      #expect(!submit.isEnabled)
      branchScreen.fields[0].currentEditor()?.selectAll(nil)
      try branchScreen.type(" fix ", intoField: 0)
      try branchScreen.type(" dev ", intoField: 1)
      #expect(await branchScreen.waitUntil(timeout: .seconds(1)) { submit.isEnabled })
      try branchScreen.click(submit)
      #expect(used.value == [.new(branch: "fix", base: "dev")])

      let repos = EditedValue([[SandboxRepoChoice]]())
      let loaded = EditedValue([String]())
      let actions = SandboxRepositoriesActions(
        setRepos: { repos.value.append($0) },
        urlProblem: { url, _ in url == "bad" ? "That isn't a URL" : nil },
        branchProblem: { _, _ in nil },
        repoName: { URL(string: $0)?.lastPathComponent ?? $0 },
        isSameRepo: { $0 == $1 },
        loadBranches: { loaded.value.append($0) })

      let urlScreen = OffscreenWindow(
        SandboxRepositoriesEditor(state: SandboxRepositoriesState(), actions: actions).makeView(
          in: .init()), width: 500, height: 400)
      defer { urlScreen.close() }
      urlScreen.settle()
      try urlScreen.type("bad", intoField: 0)
      urlScreen.settle(0.05)
      #expect(try urlScreen.shows("That isn't a URL"))
      urlScreen.fields[0].currentEditor()?.selectAll(nil)
      try urlScreen.type("  https://a.test/r.git ", intoField: 0)
      try urlScreen.press(keyCode: ComposerKey.returnKey, characters: "\r")
      #expect(repos.value == [[SandboxRepoChoice(url: "https://a.test/r.git")]])

      let app = "https://github.com/acme/app.git"
      let gh = GithubRepoOption(
        fullName: "acme/app", cloneURL: app, defaultBranch: "main", isPrivate: false)
      let secret = GithubRepoOption(
        fullName: "acme/secret", cloneURL: "https://github.com/acme/secret.git", defaultBranch: nil,
        isPrivate: true)
      let ghScreen = OffscreenWindow(
        SandboxRepositoriesEditor(
          state: SandboxRepositoriesState(
            repos: [SandboxRepoChoice(url: app, branch: "dev")], maxRepos: 3,
            githubRepos: [gh, secret], branches: ["acme/app": ["main", "dev"]]),
          actions: actions
        ).makeView(in: .init()), width: 500, height: 400)
      defer { ghScreen.close() }
      ghScreen.settle()
      #expect(loaded.value == ["acme/app"])
      try ghScreen.choose("Default (main)", in: try ghScreen.menu(at: 0))
      #expect(repos.value.last == [SandboxRepoChoice(url: app)])
      try ghScreen.choose("acme/secret", in: try ghScreen.menu(at: 1))
      #expect(repos.value.last?.count == 2)
    }

    @Test("Folder browser navigates, selects, types absolute paths, handles errors, and keeps latest read")
    func folderBrowserFlows() async throws {
      @MainActor final class Log {
        var reads: [String?] = []
        var chosen: [String] = []
        var held: [CheckedContinuation<Void, Never>] = []
        var holds = false
        var listings: [String: FolderListing] = [
          "home": FolderListing(
            path: "/home/me", parent: "/home",
            folders: [
              .init(path: "/home/me/src", name: "src"),
              .init(path: "/home/me/docs", name: "docs"),
            ]),
          "/home": FolderListing(path: "/home", parent: "/", folders: []),
          "/home/me/src": FolderListing(path: "/home/me/src", parent: "/home/me", folders: []),
        ]
        var failures: [String: String] = [:]

        func load(_ path: String?) async -> Result<FolderListing, FolderBrowseError> {
          reads.append(path)
          if holds { await withCheckedContinuation { held.append($0) } }
          let key = path ?? "home"
          if let error = failures[key] { return .failure(FolderBrowseError(message: error)) }
          return .success(listings[key] ?? FolderListing(path: path, parent: nil, folders: []))
        }
      }

      let log = Log()
      let screen = OffscreenWindow(
        FolderBrowserView(
          initialPath: nil, load: log.load, choose: { log.chosen.append($0) }, cancel: {}
        ).makeView(in: .init()))
      defer { screen.close() }
      screen.settle(0.5)
      await screen.drainTasks()

      let table = try #require(screen.allViews.lazy.compactMap { $0 as? NSTableView }.first)
      func rowPoint(_ row: Int) -> CGPoint {
        let frame = table.convert(table.rect(ofRow: row), to: screen.activeWindow.contentView)
        return CGPoint(x: frame.minX + 40, y: frame.midY)
      }
      try screen.click(rowPoint(1))
      try screen.tapButton(fromEnd: 0)
      #expect(log.chosen == ["/home/me/docs"])

      log.holds = true
      try screen.click(rowPoint(0), clickCount: 2)
      await screen.drainTasks()
      let field = try #require(screen.fields.first)
      _ = screen.activeWindow.makeFirstResponder(field)
      field.currentEditor()?.selectAll(nil)
      try screen.type("/home")
      try screen.pressReturn()
      await screen.drainTasks()
      #expect(log.reads == [nil, "/home/me/src", "/home"])
      log.held[1].resume()
      await screen.drainTasks()
      log.held[0].resume()
      await screen.drainTasks()
      #expect(field.stringValue == "/home", "stale read must not overwrite newer navigation")
    }
  }

  @Suite("New session sheet, nested agent notice and remote host manager", .serialized)
  @MainActor
  struct NewSessionSheetAndRemoteHostTests {
    @MainActor @Observable
    fileprivate final class SheetModel {
      var state: NewSessionViewState
      init(_ state: NewSessionViewState) { self.state = state }
    }

    private final class SheetHostSlot: NativeSlot {
      private let observation = NativeObservation()
      init(
        model: SheetModel, actions: NewSessionActions, initial: CreationSelection,
        in context: NativeViewContext
      ) {
        super.init(frame: .zero)
        observation.start({ model.state }) { [weak self] state in
          guard let self else { return }
          let sheet = NewSessionView(state: state, actions: actions, initialSelection: initial)
          if let content { sheet.update(content, in: context) } else {
            content = sheet.makeView(in: context)
          }
        }
      }
      @available(*, unavailable) required init?(coder: NSCoder) { nil }
    }

    private static let catalog = CreationCatalog(
      hosts: [
        CreationHost(hostId: "mac", name: "Mac", status: "online"),
        CreationHost(hostId: "gone", name: "Old box", status: "offline"),
      ],
      agents: [
        CreationAgent(id: "c1", name: "Claude One", harness: "claude", description: "Writes code"),
        CreationAgent(id: "x1", name: "", harness: "codex"),
        CreationAgent(id: "x2", name: "Codex Two", harness: "codex"),
      ])

    @Test("New session sheet cascades host/harness/agent/model picks, submits payload, and guards uncertain state")
    func newSessionSheetFlows() async throws {
      let events = EditedValue([String]())
      let created = EditedValue<[(CreationSelection, String, String)]>([])
      let changes = EditedValue([CreationSelection]())
      let unavailable = EditedValue<(@MainActor (CreationSelection) -> String?)>({ _ in nil })

      let actions = NewSessionActions(
        unavailableReason: { unavailable.value($0) },
        selectionChanged: { changes.value.append($0) },
        create: { created.value.append(($0, $1, $2)) },
        reload: { events.value.append("reload") },
        acknowledgeUncertain: { events.value.append("acknowledge") },
        cancel: { events.value.append("cancel") })

      func open(
        _ state: NewSessionViewState = NewSessionViewState(catalog: .loaded(Self.catalog)),
        initial: CreationSelection = CreationSelection()
      ) -> (OffscreenWindow<NSView>, SheetModel) {
        let model = SheetModel(state)
        let screen = OffscreenWindow(
          ComposerSheetHost { context in
            SheetHostSlot(model: model, actions: actions, initial: initial, in: context)
          })
        screen.settle(0.5)
        return (screen, model)
      }

      let (failed, _) = open(NewSessionViewState(catalog: .failed(message: "No route")))
      defer { failed.close() }
      try failed.clickElement("creation-catalog-retry")
      #expect(events.value == ["reload"])

      unavailable.value = { $0.agentId == "x1" ? "Not on this host" : nil }
      let (harnessScreen, _) = open(
        initial: CreationSelection(hostId: "mac", agentId: "c1", workspace: "", model: "fast"))
      defer { harnessScreen.close() }
      try harnessScreen.choose("Codex", in: try harnessScreen.menu(at: 1))
      await harnessScreen.settleTasks()
      #expect(changes.value.last?.agentId == "x2" && changes.value.last?.model == nil)
      unavailable.value = { _ in nil }

      let models = [
        ModelOption(id: "fast-id", model: "fast", displayName: "Fast"),
        ModelOption(id: "secret", displayName: "Secret", hidden: true),
      ]
      let (createScreen, _) = open(
        NewSessionViewState(catalog: .loaded(Self.catalog), models: .loaded(models)),
        initial: CreationSelection(hostId: "mac", agentId: "c1"))
      defer { createScreen.close() }
      try createScreen.type("/src/app", intoField: 0)
      try createScreen.type("A title", intoField: 1)
      let msgField = try #require(
        createScreen.drawnViews.compactMap { $0 as? ContentField }.first {
          $0.accessibilityIdentifier() == "creation-first-message"
        })
      msgField.focus()
      try createScreen.type("Fix it")
      try createScreen.choose("Fast", in: try createScreen.menu(at: 3))
      await createScreen.settleTasks()
      let createBtn = try #require(
        createScreen.drawnViews.compactMap { $0 as? NSButton }.first { $0.title == "Create" })
      try createScreen.click(createBtn)
      let submission = try #require(created.value.first)
      #expect(
        submission.0.hostId == "mac" && submission.0.workspace == "/src/app"
          && submission.0.model == "fast" && submission.1 == "A title" && submission.2 == "Fix it")

      let (uncertain, model) = open(
        NewSessionViewState(catalog: .loaded(Self.catalog), phase: .uncertain(message: "Lost it")))
      defer { uncertain.close() }
      uncertain.scrollToEnd()
      let disabledCreate = try #require(
        uncertain.drawnViews.compactMap { $0 as? NSButton }.first { $0.title == "Create" })
      #expect(!disabledCreate.isEnabled)
      try uncertain.clickElement("creation-acknowledge-uncertain")
      #expect(events.value.last == "acknowledge")
      model.state.phase = .editing
      await uncertain.settleTasks()
      #expect(disabledCreate.isEnabled)

      // Workspaces menu populates path; long title blocks Create; creating locks buttons; failed allows retry.
      let (wsScreen, _) = open(
        NewSessionViewState(
          catalog: .loaded(Self.catalog),
          workspaces: .loaded([CreationWorkspace(path: "/src/one", name: "one")])))
      defer { wsScreen.close() }
      try wsScreen.choose("/src/one", in: try wsScreen.menu(at: 3))
      await wsScreen.settleTasks()
      #expect(wsScreen.fields.first?.stringValue == "/src/one")

      let (longTitle, _) = open()
      defer { longTitle.close() }
      try longTitle.type("", intoField: 1)
      try longTitle.press(keyCode: 0, characters: String(repeating: "t", count: 121))
      await longTitle.settleTasks()
      #expect(try longTitle.shows("Titles can be up to 120 characters."))
      let blockedCreate = try #require(
        longTitle.drawnViews.compactMap { $0 as? NSButton }.first { $0.title == "Create" })
      #expect(!blockedCreate.isEnabled)

      let (creating, _) = open(
        NewSessionViewState(catalog: .loaded(Self.catalog), phase: .creating))
      defer { creating.close() }
      #expect(try creating.shows("Creating the session"))
      let creatingCancel = try #require(
        creating.drawnViews.compactMap { $0 as? NSButton }.first { $0.title == "Cancel" })
      #expect(!creatingCancel.isEnabled)

      let (failedCreate, _) = open(
        NewSessionViewState(catalog: .loaded(Self.catalog), phase: .failed(message: "Refused")))
      defer { failedCreate.close() }
      #expect(try failedCreate.shows("Refused"))
      let retryBtn = try #require(
        failedCreate.drawnViews.compactMap { $0 as? NSButton }.first { $0.title == "Create" })
      let priorCreated = created.value.count
      try failedCreate.click(retryBtn)
      #expect(created.value.count == priorCreated + 1)

      let noticeLog = HostLog()
      let notice = OffscreenWindow(
        NewSessionNotice(
          title: "Add nested agent", message: "Source session is unavailable.",
          action: (title: "Continue in a new session", run: { noticeLog.add("continue") })
        ).makeView(in: .init()), width: 600, height: 400)
      defer { notice.close() }
      try notice.clickControl(at: 0)
      #expect(noticeLog.entries == ["continue"])
    }

    @Test("Remote host manager persists history, launches instance types, searches live hosts, and retains failed probes")
    func remoteHostManagerFlows() async throws {
      let suite = UUID().uuidString
      let defaults = try #require(UserDefaults(suiteName: suite))
      defer { defaults.removePersistentDomain(forName: suite) }
      let history = RemoteHostLaunchHistory(defaults: defaults)
      let server = try #require(URL(string: "https://example.test/service"))

      let send = EditedValue<(@MainActor (RemoteHostEvent) -> Void)?>(nil)
      let baseProvider = RemoteHostProvider(name: "Test", instanceTypes: []) { _, _, _, emit in
        send.value = emit
        return NSTextField(labelWithString: "Setup")
      }
      let terminal = try history.start(.launch("large"), name: "build", server: server, provider: baseProvider)
      send.value?(.hostname("build.example.test"))
      send.value?(.exited(7))
      await Task.yield()
      let restored = RemoteHostLaunchHistory(defaults: defaults)
      let record = try #require(restored.records(for: server).first)
      #expect(record.id == terminal.id && record.status(active: false) == "Failed (exit 7)")

      let chosen = EditedValue([String]())
      let live = RemoteHostInventory(
        tools: [], discover: { ["build": "node.example.test", "other": "spare.example.test"] },
        status: { _ in .init(state: "running", region: "east", type: "medium") })
      let liveProvider = RemoteHostProvider(
        name: "Compute", instanceTypes: ["small"], canRestart: true, live: live
      ) { operation, name, url, _ in
        chosen.value.append("\(operation.detail ?? operation.label) \(name) \(url.absoluteString)")
        return NSTextField(labelWithString: "Host terminal")
      }
      let root = NativeSlot(frame: .zero)
      var context = NativeViewContext(view: root)
      context.appearsActive = true
      context.remoteHostProviderSource = RemoteHostProviderSource(history: history) { liveProvider }
      root.content = ConnectHostSheet(serverURL: "https://example.test") {}.makeView(in: context)
      let screen = OffscreenWindow(root, width: 640, height: 600)
      defer { screen.close() }
      #expect(try await screen.waitUntil { try screen.shows("node.example.test") })
      try screen.type("build", intoField: 0)
      #expect(try await screen.waitUntil { try !screen.shows("spare.example.test") })
      try screen.choose("Connect Omni", in: try screen.menu(at: 0))
      #expect(try await screen.waitUntil { try screen.shows("Host terminal") })
      #expect(chosen.value.last?.contains("build https://example.test") == true)

      let readings = RemoteHostReadings(known: ["removed": "removed.test"])
      await readings.refresh(
        RemoteHostInventory(
          tools: [], discover: { ["new": "new.test"] },
          status: { _ in .init(state: "running") }), historical: [])
      await readings.refresh(
        RemoteHostInventory(
          tools: [], discover: { ["new": "new.test"] },
          status: { _ in throw URLError(.timedOut) }), historical: [])
      #expect(readings.failures["new"] != nil && readings.reports["new"]?.state == "running")
    }
  }
#endif
