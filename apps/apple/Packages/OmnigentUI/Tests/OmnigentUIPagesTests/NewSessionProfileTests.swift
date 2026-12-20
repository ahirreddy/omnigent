#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  /// The sandbox's profile list, and the form that names a new worktree's branch.
  @Suite("New session: profiles and branches", .serialized)
  @MainActor
  struct NewSessionProfileTests {
    @MainActor
    private final class Log {
      var selected: [String] = []
      var retries = 0
      var closes = 0
      var used: [NewSessionWorktreeChoice] = []
    }

    private let log = Log()

    /// Present native sheets from the test window, just as the session page does.
    private func screen(
      _ content: (NativeViewContext) -> NSView
    ) -> OffscreenWindow<NSView> {
      let anchor = NativeSlot(frame: .zero)
      anchor.content = content(NativeViewContext(view: anchor))
      return OffscreenWindow(anchor, width: 800, height: 200)
    }

    // MARK: Profiles

    private func profile(_ name: String, detail: String = "") -> SandboxProfileOption {
      SandboxProfileOption(id: name, name: name, description: detail, revision: "1")
    }

    private func list(
      _ state: SandboxProfilesState,
      search: (@MainActor (String) async -> Result<[SandboxProfileOption], FolderBrowseError>)? =
        nil,
      retry: Bool = false
    ) -> OffscreenWindow<NSView> {
      let log = log
      var retryAction: (@MainActor () -> Void)?
      if retry { retryAction = { log.retries += 1 } }
      let screen = OffscreenWindow(
        SandboxProfileList(
          state: state,
          actions: SandboxProfilesActions(
            select: { log.selected.append($0.name) }, search: search, retry: retryAction),
          close: { log.closes += 1 }
        ).makeView(in: .init()), width: 320, height: 320)
      screen.settle()
      return screen
    }

    @Test("Each state of the chip reads as itself")
    func profileLabels() {
      #expect(SandboxProfilesState(selected: profile("A")).label == "A")
      #expect(SandboxProfilesState(isLoading: true).label == "Loading profiles\u{2026}")
      #expect(SandboxProfilesState(error: "x").label == "Profiles unavailable")
      #expect(SandboxProfilesState().label == "No profiles available")
      #expect(SandboxProfilesState(profiles: [profile("A")]).label == "Choose profile")
    }

    @Test("Short catalogs offer Long Running directly and send the selected profile revision")
    func inlineProfiles() throws {
      let standard = profile("x86")
      let persistent = SandboxProfileOption(
        id: "persistent", name: "Long Running", description: "Keeps running when idle.",
        revision: "7")
      var state = SandboxProfilesState(
        profiles: [profile("ARM"), standard, persistent], selected: standard)
      var chosen: SandboxProfileOption?
      func view() -> NSView {
        SandboxProfilePicker(
          state: state, actions: SandboxProfilesActions(select: { chosen = $0 })
        ).makeView(in: .init())
      }
      let screen = OffscreenWindow(view(), width: 380, height: 40)
      defer { screen.close() }
      screen.settle()
      let control = try #require(screen.segmentedControls.first)
      #expect(control.selectedSegment == 1)
      #expect(control.label(forSegment: 2) == persistent.name)
      #expect(control.toolTip(forSegment: 2) == persistent.description)
      control.selectedSegment = 2
      control.sendAction(control.action, to: control.target)
      #expect(chosen == persistent)
      state.isStale = true
      #expect(view() is NSButton)
      state.isStale = false
      state.hasMore = true
      #expect(view() is NSButton)
    }

    @Test("The chip opens the list")
    func profileChip() throws {
      let screen = screen { context in
        SandboxProfilePicker(
          state: SandboxProfilesState(profiles: [profile("Team")], selected: profile("Team")),
          actions: SandboxProfilesActions(select: { _ in })
        ).makeView(in: context)
      }
      defer { screen.close() }
      screen.settle()
      #expect(try screen.shows("Team"))
      try screen.tapButton(0)
      screen.settle(0.2)
      #expect(screen.window.attachedSheet != nil)
      #expect(try screen.shows("Team"))
    }

    @Test("Picking a profile selects it and closes")
    func profilePick() throws {
      let screen = list(
        SandboxProfilesState(profiles: [profile("One", detail: "The first"), profile("Two")]))
      defer { screen.close() }
      #expect(try screen.shows("The first"))
      try screen.tapButton(1)
      #expect(log.selected == ["Two"])
      #expect(log.closes == 1)
    }

    @Test("Loading, none, more than shown and failure each say so")
    func profileStates() throws {
      let loading = list(SandboxProfilesState(isLoading: true))
      defer { loading.close() }
      // A busy machine can take more than one settle to draw the spinner's label.
      _ = try MainLoop.settle(until: { try loading.shows("Loading profiles\u{2026}") })
      #expect(try loading.shows("Loading profiles\u{2026}"))

      let none = list(SandboxProfilesState())
      defer { none.close() }
      #expect(try none.shows("No sandbox profiles available for this provider."))

      let more = list(SandboxProfilesState(profiles: [profile("One")], hasMore: true))
      defer { more.close() }
      #expect(try more.shows("Showing the first profiles. Search to find others."))

      let failed = list(SandboxProfilesState(error: "Provider down"), retry: true)
      defer { failed.close() }
      #expect(try failed.shows("Provider down"))
      try failed.tapButton(fromEnd: 0)
      #expect(log.retries == 1)
    }

    @Test("Search shows what it finds, or that it found nothing, or why it failed")
    func profileSearch() async throws {
      let found = profile("Found")
      let screen = list(
        SandboxProfilesState(profiles: [profile("One")], error: "Stale"),
        search: { text in
          switch text {
          case "hit": .success([found])
          case "miss": .success([])
          default: .failure(FolderBrowseError(message: "Search failed"))
          }
        })
      defer { screen.close() }
      #expect(screen.fields.first?.placeholderString == "Search profiles")
      #expect(try screen.shows("Stale"))
      try screen.type("hit", intoField: 0)
      #expect(try await screen.eventually { try screen.shows("Found") })
      #expect(try !screen.shows("One"))
      #expect(try !screen.shows("Stale"))
      try screen.tapButton(1)
      #expect(log.selected == ["Found"])

      screen.fields[0].currentEditor()?.selectAll(nil)
      try screen.type("miss", intoField: 0)
      #expect(try await screen.eventually { try screen.shows("No matching profiles.") })

      screen.fields[0].currentEditor()?.selectAll(nil)
      try screen.type("boom", intoField: 0)
      #expect(try await screen.eventually { try screen.shows("Search failed") })
    }

    @Test("A slow search answering late can't replace a newer one, or leave the list searching")
    func staleProfileSearch() async throws {
      var held: [CheckedContinuation<Result<[SandboxProfileOption], FolderBrowseError>, Never>] = []
      let late = profile("Late")
      let fresh = profile("Fresh")
      let screen = list(
        SandboxProfilesState(profiles: [profile("One")]),
        search: { text in
          guard text == "slow" else { return .success([fresh]) }
          return await withCheckedContinuation { held.append($0) }
        })
      defer { screen.close() }
      try screen.type("slow", intoField: 0)
      #expect(
        try await screen.eventually { try held.count == 1 && screen.shows("Loading profiles") })

      screen.fields[0].currentEditor()?.selectAll(nil)
      try screen.type("quick", intoField: 0)
      #expect(try await screen.eventually { try screen.shows("Fresh") })

      try #require(held.first).resume(returning: .success([late]))
      await screen.drainTasks()
      screen.settle(0.05)
      #expect(try screen.shows("Fresh"))
      #expect(try !screen.shows("Late"))
      #expect(try !screen.shows("Loading profiles"))
    }

    @Test("Clearing the search while one is out shows the list again, not a search in progress")
    func clearedProfileSearch() async throws {
      var held: [CheckedContinuation<Result<[SandboxProfileOption], FolderBrowseError>, Never>] = []
      let screen = list(
        SandboxProfilesState(profiles: [profile("One")]),
        search: { _ in await withCheckedContinuation { held.append($0) } })
      defer { screen.close() }
      try screen.type("slow", intoField: 0)
      #expect(
        try await screen.eventually { try held.count == 1 && screen.shows("Loading profiles") })

      screen.fields[0].currentEditor()?.selectAll(nil)
      try screen.press(keyCode: 51, characters: "\u{7F}")
      screen.settle(0.05)
      #expect(try await screen.eventually { try screen.shows("One") })
      #expect(try !screen.shows("Loading profiles"))
      try #require(held.first).resume(returning: .success([]))
      await screen.drainTasks()
      screen.settle(0.05)
      #expect(try screen.shows("One"))
    }

  }

  extension NewSessionProfileTests {
    // MARK: Naming a branch

    @Test("A new branch needs a valid name, and is sent trimmed from its base")
    func branchForm() async throws {
      let log = log
      let screen = OffscreenWindow(
        NewWorktreeBranchForm(
          branch: .local(""), base: .local(""), isValidBranch: { $0.hasPrefix("f") },
          use: { log.used.append($0) }, cancel: {}
        ).makeView(in: .init()), width: 400, height: 200)
      defer { screen.close() }
      screen.settle()
      try screen.type("nope", intoField: 0)
      await screen.drainTasks()
      let submit = try #require(
        screen.allViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == "new-session-use-branch"
        })
      #expect(!submit.isEnabled)
      screen.fields[0].currentEditor()?.selectAll(nil)
      try screen.type(" fix ", intoField: 0)
      try screen.type(" dev ", intoField: 1)
      #expect(await screen.waitUntil(timeout: .seconds(1)) { submit.isEnabled })
      try screen.click(submit)
      #expect(log.used == [.new(branch: "fix", base: "dev")])
    }

    @Test("With no validator any name will do; Cancel chooses nothing")
    func branchFormDefaults() async throws {
      let log = log
      let screen = OffscreenWindow(
        NewWorktreeBranchForm(
          branch: .local(""), base: .local(""), isValidBranch: nil, use: { log.used.append($0) },
          cancel: { log.closes += 1 }
        ).makeView(in: .init()), width: 400, height: 200)
      defer { screen.close() }
      screen.settle()
      let cancel = try #require(
        screen.allViews.compactMap { $0 as? NSButton }.first {
          $0.title == "Cancel"
        })
      try screen.click(cancel)
      #expect(log.closes == 1)
      try screen.type("x", intoField: 0)
      await screen.drainTasks()
      let handled = try screen.pressShortcut(
        keyCode: ComposerKey.returnKey, characters: "\r", modifiers: [])
      #expect(handled)
      #expect(log.used == [.new(branch: "x", base: "")])
    }

    @Test("New Worktree opens the form on the current branch, or the default base")
    func branchFormOpens() throws {
      var options = NewSessionOptions(
        folder: "/a", offersWorktrees: true, defaultBaseBranch: " main ")
      var actions = NewSessionOptionActions()
      actions.selectWorktree = { _ in }
      let fresh = screen { context in
        NewSessionOptionsBar(options: options, actions: actions)
          .makeView(in: context)
      }
      defer { fresh.close() }
      fresh.settle()
      try fresh.choose("New Worktree\u{2026}", in: try fresh.menu(at: 1))
      fresh.settle(0.2)
      #expect(fresh.window.attachedSheet != nil)
      #expect(fresh.fields.map(\.stringValue) == ["", "main"])

      options.worktree = .new(branch: "fix", base: "dev")
      let current = screen { context in
        NewSessionOptionsBar(options: options, actions: actions)
          .makeView(in: context)
      }
      defer { current.close() }
      current.settle()
      try current.choose("New Worktree\u{2026}", in: try current.menu(at: 1))
      current.settle(0.2)
      #expect(current.window.attachedSheet != nil)
      #expect(current.fields.map(\.stringValue) == ["fix", "dev"])
    }

    @Test("Cancel in the options bar's New Worktree form closes it and chooses no worktree")
    func branchFormCancelsInTheBar() throws {
      var chosen: [NewSessionWorktreeChoice] = []
      var actions = NewSessionOptionActions()
      actions.selectWorktree = { chosen.append($0) }
      let screen = screen { context in
        NewSessionOptionsBar(
          options: NewSessionOptions(folder: "/a", offersWorktrees: true), actions: actions
        )
        .makeView(in: context)
      }
      defer { screen.close() }
      screen.settle()
      try screen.choose("New Worktree\u{2026}", in: try screen.menu(at: 1))
      screen.settle(0.2)
      #expect(screen.window.attachedSheet != nil)
      let cancel = try #require(
        screen.allViews.compactMap { $0 as? NSButton }.first { $0.title == "Cancel" })
      try screen.click(cancel)
      #expect(MainLoop.settle(until: { screen.window.attachedSheet == nil }))
      #expect(chosen.isEmpty)
    }
  }
#endif
