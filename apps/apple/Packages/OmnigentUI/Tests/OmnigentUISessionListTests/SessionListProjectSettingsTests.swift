#if os(macOS)
  import AppKit
  import Observation
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @MainActor
  @Observable
  private final class SettingsHost {
    var draft = ProjectSettingsDraft()
    var calls: [String] = []
  }

  @Suite("Session list: project settings", .serialized)
  @MainActor
  struct SessionListProjectSettingsTests {
    private func sheet(_ host: SettingsHost, _ state: ProjectSettingsViewState)
      -> OffscreenWindow<NSView>
    {
      let screen = OffscreenWindow(NSView(), width: 700, height: 700)
      let model = ProjectSettingsSheet(
        state: state, draft: NativeValue(get: { host.draft }, set: { host.draft = $0 }),
        actions: ProjectSettingsActions(
          save: { host.calls.append("save") }, cancel: { host.calls.append("cancel") }))
      let context = NativeViewContext(view: screen.host)
      let presented = context.presentSheet(
        "Project Settings", size: CGSize(width: 540, height: 620), showsDone: false
      ) { model.makeView(in: $0) }
      #expect(presented != nil)
      screen.settle()
      return screen
    }

    private var loaded: ProjectSettingsViewState {
      var state = ProjectSettingsViewState(projectName: "Work", phase: .loaded)
      state.hosts = [ProjectSettingsChoice(id: "mac", title: "My Mac")]
      state.agents = [ProjectSettingsChoice(id: "a", title: "Agent A")]
      state.models = [ProjectSettingsChoice(id: "m", title: "Model M")]
      state.efforts = [ProjectSettingsChoice(id: "high", title: "High")]
      return state
    }

    @Test("While loading there's a spinner, no fields, and Save is off")
    func loading() throws {
      let host = SettingsHost()
      let screen = sheet(host, ProjectSettingsViewState(projectName: "Work", phase: .loading))
      defer { screen.close() }
      #expect(try screen.shows("Project Settings"))
      #expect(try !screen.shows("Random worktree"))
      #expect(screen.pickers.isEmpty)
    }

    @Test("A failed read says why and that Save is off so nothing is overwritten")
    func failed() throws {
      let host = SettingsHost()
      let screen = sheet(
        host, ProjectSettingsViewState(projectName: "Work", phase: .failed("boom")))
      defer { screen.close() }
      #expect(try screen.shows(containing: "boom"))
      #expect(try screen.shows(containing: "Saving is off"))
      #expect(try !screen.shows("Random worktree"))
    }

    @Test("A folder host asks for a working directory; no host says to pick one first")
    func workingDirectory() throws {
      var state = loaded
      let noHost = SettingsHost()
      let empty = sheet(noHost, state)
      defer { empty.close() }
      #expect(try empty.shows("Pick a host first"))
      #expect(try empty.shows("Where new sessions run by default."))

      state.hostTakesFolder = true
      let host = SettingsHost()
      let filling = sheet(host, state)
      defer { filling.close() }
      #expect(try !filling.shows("Pick a host first"))
      try filling.click(#require(filling.firstTextField))
      try filling.type("/repo")
      #expect(host.draft.workspace == "/repo")

      // A host chosen that takes no folder has nothing to ask.
      state.hostTakesFolder = false
      let chosen = SettingsHost()
      chosen.draft.hostID = "mac"
      let without = sheet(chosen, state)
      defer { without.close() }
      #expect(try !without.shows("Pick a host first"))
      #expect(without.firstTextField == nil)
    }

    @Test("The host and agent pickers offer No default and the choices, and store the pick")
    func pickers() throws {
      let host = SettingsHost()
      var state = loaded
      state.agents.append(
        ProjectSettingsChoice(id: "b", title: "Agent B (Needs sign-in)", isDisabled: true))
      let screen = sheet(host, state)
      defer { screen.close() }
      #expect(screen.pickers.count == 2)
      let menu = try screen.openMenu(screen.pickers[0])
      #expect(menu.titles == ["No default", "My Mac"])
      try screen.choose("My Mac", in: menu)
      #expect(host.draft.hostID == "mac")
      let agents = try screen.openMenu(screen.pickers[1])
      #expect(agents.item(named: "Agent B (Needs sign-in)")?.isEnabled == false)
      try screen.choose("Agent A", in: agents)
      #expect(host.draft.agentID == "a")
      try screen.pick("No default", in: screen.pickers[1])
      #expect(host.draft.agentID == nil)
    }

    @Test("Model and effort show only when the agent has them")
    func modelAndEffort() throws {
      var state = loaded
      state.showsModel = true
      let modelOnly = SettingsHost()
      let first = sheet(modelOnly, state)
      defer { first.close() }
      #expect(first.pickers.count == 3)
      try first.pick("Model M", in: first.pickers[2])
      #expect(modelOnly.draft.model == "m")

      state.showsEffort = true
      let both = SettingsHost()
      let second = sheet(both, state)
      defer { second.close() }
      #expect(second.pickers.count == 4)
      try second.pick("High", in: second.pickers[3])
      #expect(both.draft.effort == "high")
    }

    @Test("Random worktree reveals the base branch")
    func worktree() async throws {
      let host = SettingsHost()
      let screen = sheet(host, loaded)
      defer { screen.close() }
      #expect(screen.firstTextField == nil)
      try screen.click(screen.projectButton("project-settings-worktree"))
      await screen.settleTasks()
      #expect(host.draft.useWorktree)
      try screen.click(#require(screen.firstTextField))
      try screen.type("main")
      #expect(host.draft.baseBranch == "main")
    }

    @Test("Cancel and Save tell the host")
    func buttons() throws {
      let host = SettingsHost()
      let screen = sheet(host, loaded)
      defer { screen.close() }
      try screen.click(screen.projectButton("project-settings-save"))
      #expect(host.calls == ["save"])
      try screen.click(screen.projectButton("Cancel"))
      #expect(host.calls == ["save", "cancel"])
    }

    @Test("Save is off while saving, loading, or after a failed read; Cancel still works")
    func saveDisabled() throws {
      var saving = loaded
      saving.isSaving = true
      let states = [
        saving, ProjectSettingsViewState(projectName: "Work", phase: .loading),
        ProjectSettingsViewState(projectName: "Work", phase: .failed("boom")),
      ]
      for state in states {
        let host = SettingsHost()
        let screen = sheet(host, state)
        defer { screen.close() }
        #expect(try !screen.projectButton("project-settings-save").isEnabled)
        try screen.click(screen.projectButton("Cancel"))
        #expect(host.calls == ["cancel"])
      }
    }

    @Test("A failed save shows its reason")
    func saveError() throws {
      var state = loaded
      state.saveError = "Couldn't save"
      let screen = sheet(SettingsHost(), state)
      defer { screen.close() }
      #expect(try screen.shows("Couldn't save"))
    }
  }
#endif
