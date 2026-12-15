#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import Observation
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  /// The sheet's inputs, which a test changes as the app's store would.
  @MainActor @Observable
  final class NewSessionSheetModel {
    var state: NewSessionViewState

    init(_ state: NewSessionViewState) { self.state = state }
  }

  /// Records what the sheet asks of its host.
  @MainActor
  final class NewSessionLog {
    var events: [String] = []
    var created: [Created] = []
    var changes: [CreationSelection] = []
    var unavailable: @MainActor (CreationSelection) -> String? = { _ in nil }

    struct Created {
      let selection: CreationSelection
      let title: String
      let message: String
    }

    func actions(reload: Bool = true, acknowledge: Bool = true) -> NewSessionActions {
      NewSessionActions(
        unavailableReason: { selection in self.unavailable(selection) },
        selectionChanged: { selection in self.changes.append(selection) },
        create: { selection, title, message in
          self.created.append(Created(selection: selection, title: title, message: message))
        },
        reload: reload ? recorder("reload") : nil,
        acknowledgeUncertain: acknowledge ? recorder("acknowledge") : nil,
        cancel: recorder("cancel"))
    }

    private func recorder(_ name: String) -> @MainActor () -> Void {
      { self.events.append(name) }
    }
  }

  /// Keeps the sheet's draft and first responder when a catalog refreshes.
  private final class NewSessionSheetScreen: NativeSlot {
    private let observation = NativeObservation()

    init(
      model: NewSessionSheetModel, actions: NewSessionActions,
      initial: CreationSelection, in context: NativeViewContext
    ) {
      super.init(frame: .zero)
      observation.start(
        { model.state },
        deliver: { [weak self] state in
          guard let self else { return }
          let sheet = NewSessionView(state: state, actions: actions, initialSelection: initial)
          if let content {
            sheet.update(content, in: context)
          } else {
            content = sheet.makeView(in: context)
          }
        })
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }
  }

  /// The new-session sheet: where it runs, what's in it, and what Create sends.
  @Suite("New session sheet", .serialized)
  @MainActor
  struct NewSessionSheetTests {
    fileprivate let log = NewSessionLog()

    fileprivate static let catalog = CreationCatalog(
      hosts: [
        CreationHost(hostId: "mac", name: "Mac", status: "online"),
        CreationHost(hostId: "gone", name: "Old box", status: "offline"),
        CreationHost(hostId: "box", name: "Sandbox", status: "online", sandboxProvider: "e2b"),
      ],
      agents: [
        CreationAgent(id: "c1", name: "Claude One", harness: "claude", description: "Writes code"),
        CreationAgent(id: "x1", name: "", harness: "codex"),
        CreationAgent(id: "x2", name: "Codex Two", harness: "codex"),
        CreationAgent(id: "n1", name: "No harness"),
      ])

    fileprivate func open(
      _ state: NewSessionViewState = NewSessionViewState(catalog: .loaded(Self.catalog)),
      initial: CreationSelection = CreationSelection(),
      reload: Bool = true, acknowledge: Bool = true
    ) -> (OffscreenWindow<NSView>, NewSessionSheetModel) {
      let model = NewSessionSheetModel(state)
      let actions = log.actions(reload: reload, acknowledge: acknowledge)
      let screen = OffscreenWindow(
        ComposerSheetHost { context in
          NewSessionSheetScreen(model: model, actions: actions, initial: initial, in: context)
        })
      screen.settle(0.5)
      return (screen, model)
    }

    private func action(_ title: String, in screen: OffscreenWindow<NSView>) throws -> NSButton {
      try #require(screen.drawnViews.compactMap { $0 as? NSButton }.first { $0.title == title })
    }

    fileprivate func tapCreate(_ screen: OffscreenWindow<NSView>) throws {
      let create = try action("Create", in: screen)
      #expect(create.isEnabled)
      try screen.click(create)
    }

    fileprivate func expectCreateDisabled(
      _ screen: OffscreenWindow<NSView>,
      sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
      log.events = []
      let create = try action("Create", in: screen)
      #expect(!create.isEnabled, sourceLocation: sourceLocation)
      try screen.click(create)
      #expect(log.created.isEmpty, sourceLocation: sourceLocation)
      try screen.click(action("Cancel", in: screen))
      #expect(log.events == ["cancel"], sourceLocation: sourceLocation)
    }

    /// The picker labelled `name`: the form's pickers in order are host, harness, agent, model.
    private enum PickerRow: Int {
      case host, harness, agent
    }

    private func picker(
      _ row: PickerRow, _ screen: OffscreenWindow<NSView>
    ) throws -> NSMenu {
      try screen.menu(at: row.rawValue)
    }

    @Test("While the catalog loads the sheet says so, and Create does nothing")
    func loading() throws {
      for phase in [LoadPhase<CreationCatalog>.idle, .loading] {
        let (screen, _) = open(NewSessionViewState(catalog: phase))
        defer { screen.close() }
        #expect(try screen.shows("Loading hosts and agents"))
        try expectCreateDisabled(screen)
      }
    }

    @Test("A failed catalog says why and tries again; with no retry there's no button")
    func failedCatalog() throws {
      let (screen, _) = open(NewSessionViewState(catalog: .failed(message: "No route")))
      defer { screen.close() }
      #expect(try screen.shows("No route"))
      #expect(try screen.shows("Try Again"))
      let withRetry = screen.buttons.count
      try screen.clickElement("creation-catalog-retry")
      #expect(log.events == ["reload"])

      let (bare, _) = open(
        NewSessionViewState(catalog: .failed(message: "No route")), reload: false)
      defer { bare.close() }
      #expect(try !bare.shows("Try Again"))
      #expect(bare.buttons.count == withRetry - 1)
    }

    @Test("Cancel closes the sheet")
    func cancel() throws {
      let (screen, _) = open()
      defer { screen.close() }
      try screen.click(action("Cancel", in: screen))
      #expect(log.events == ["cancel"])
    }

    @Test("The host picker marks hosts that can't run, and picking one clears what was on it")
    func hostPicker() throws {
      let (screen, _) = open(
        initial: CreationSelection(hostId: "mac", workspace: "/old", model: "fast"))
      defer { screen.close() }
      let menu = try picker(.host, screen)
      let titles = menu.items.map(\.title)
      #expect(titles.contains("Choose a host"))
      #expect(titles.contains { $0.contains("Old box") })
      try screen.choose(try #require(titles.first { $0.contains("Old box") }), in: menu)
      let change = try #require(log.changes.last)
      #expect(change.hostId == "gone")
      #expect(change.workspace.isEmpty)
      #expect(change.model == nil)
    }

    @Test("A harness narrows the agents, and picks a ready one when the chosen one is gone")
    func harnessPicker() async throws {
      log.unavailable = { $0.agentId == "x1" ? "Not on this host" : nil }
      let (screen, _) = open(initial: CreationSelection(agentId: "c1"))
      defer { screen.close() }
      #expect(try screen.shows("Writes code"))
      let harnesses = try picker(.harness, screen)
      #expect(harnesses.items.map(\.title) == ["Any harness", "Claude Code", "Codex"])
      try screen.choose("Codex", in: harnesses)
      await screen.settleTasks()
      #expect(log.changes.last?.agentId == "x2")
      let agents = try picker(.agent, screen)
      // A nameless agent shows its id.
      #expect(agents.items.map(\.title) == ["Choose an agent", "x1", "Codex Two"])
      #expect(try !screen.shows("Writes code"))
    }

    @Test("With every agent unavailable the first is still chosen, so the reason shows")
    func harnessAllUnavailable() throws {
      log.unavailable = { _ in "Nothing can run" }
      let (screen, _) = open()
      defer { screen.close() }
      #expect(try screen.shows("Nothing can run"))
      try screen.choose("Codex", in: try picker(.harness, screen))
      #expect(log.changes.last?.agentId == "x1")
    }

    @Test("A harness that still has the chosen agent leaves it alone")
    func harnessKeepsAgent() throws {
      let (screen, _) = open(initial: CreationSelection(agentId: "x2"))
      defer { screen.close() }
      try screen.choose("Codex", in: try picker(.harness, screen))
      #expect(log.changes.isEmpty)
    }

    @Test("Picking an agent tells the host, and clears the model")
    func agentPicker() async throws {
      let (screen, _) = open(initial: CreationSelection(model: "fast"))
      defer { screen.close() }
      try screen.choose("Claude One", in: try picker(.agent, screen))
      await screen.settleTasks()
      #expect(log.changes.last?.agentId == "c1")
      #expect(log.changes.last?.model == nil)
      #expect(try screen.shows("Writes code"))
    }

    @Test("Create sends the selection, title and first message as typed")
    func create() async throws {
      let (screen, _) = open(initial: CreationSelection(hostId: "mac", agentId: "c1"))
      defer { screen.close() }
      let fields = screen.drawnViews.compactMap { $0 as? ContentField }
      #expect(fields.count == 3)
      try screen.type("/src/app", intoField: 0)
      try screen.type("A title", intoField: 1)
      let message = try #require(
        fields.first {
          $0.accessibilityIdentifier() == "creation-first-message"
        })
      message.focus()
      try screen.type("Fix it")
      await screen.settleTasks()
      try tapCreate(screen)
      let created = try #require(log.created.first)
      #expect(created.selection.hostId == "mac")
      #expect(created.selection.agentId == "c1")
      #expect(created.selection.workspace == "/src/app")
      #expect(created.title == "A title")
      #expect(created.message == "Fix it")
    }

    @Test("Why Create is disabled shows, and it stays disabled")
    func blocked() throws {
      log.unavailable = { _ in "Choose a host first." }
      let (screen, _) = open()
      defer { screen.close() }
      #expect(try screen.shows("Choose a host first."))
      try expectCreateDisabled(screen)
    }

    @Test("A title over the limit blocks Create")
    func longTitle() async throws {
      let (screen, _) = open()
      defer { screen.close() }
      // Focuses the title, then enters it as one key event, as an input method does.
      try screen.type("", intoField: 1)
      try screen.press(keyCode: 0, characters: String(repeating: "t", count: 121))
      await screen.settleTasks()
      #expect(try screen.shows("Titles can be up to 120 characters."))
      try expectCreateDisabled(screen)
    }

  }

  extension NewSessionSheetTests {
    // MARK: Folders and models

    @Test("The folder menu fills in the workspace")
    func workspaces() async throws {
      let folders = [CreationWorkspace(path: "/src/one", name: "one")]
      let (screen, _) = open(
        NewSessionViewState(catalog: .loaded(Self.catalog), workspaces: .loaded(folders)))
      defer { screen.close() }
      // The model picker is last, the folder menu just before it.
      let menu = try screen.menu(at: 3)
      try screen.choose("/src/one", in: menu)
      await screen.settleTasks()
      #expect(screen.fields.first?.stringValue == "/src/one")
    }

    @Test("Folders that are loading or failed each say so, and typing still works")
    func workspaceStates() throws {
      let (failed, _) = open(
        NewSessionViewState(catalog: .loaded(Self.catalog), workspaces: .failed(message: "Denied."))
      )
      defer { failed.close() }
      #expect(try failed.shows("Folders could not be loaded: Denied. Enter an absolute path."))

      let (loading, _) = open(
        NewSessionViewState(catalog: .loaded(Self.catalog), workspaces: .loading))
      defer { loading.close() }
      #expect(loading.allViews.contains { $0 is NSProgressIndicator })
      #expect(try !loading.shows("Choose a Folder"))
    }

    @Test("Only models that aren't hidden are offered, and the choice is what's sent")
    func models() throws {
      let models = [
        ModelOption(id: "fast-id", model: "fast", displayName: "Fast"),
        ModelOption(id: "slow", displayName: "Slow"),
        ModelOption(id: "secret", displayName: "Secret", hidden: true),
      ]
      let (screen, _) = open(
        NewSessionViewState(catalog: .loaded(Self.catalog), models: .loaded(models)))
      defer { screen.close() }
      let menu = try screen.menu(at: 3)
      #expect(menu.items.map(\.title) == ["Harness default", "Fast", "Slow"])
      try screen.choose("Fast", in: menu)
      try tapCreate(screen)
      #expect(log.created.first?.selection.model == "fast")
    }

    @Test("Models that are loading or failed each say so")
    func modelStates() throws {
      let (loading, _) = open(NewSessionViewState(catalog: .loaded(Self.catalog), models: .loading))
      defer { loading.close() }
      #expect(try loading.shows("Loading models"))

      let (failed, _) = open(
        NewSessionViewState(catalog: .loaded(Self.catalog), models: .failed(message: "Timed out")))
      defer { failed.close() }
      #expect(try failed.shows("Models could not be loaded: Timed out"))
    }

    @Test("While creating, nothing can be changed or sent twice")
    func creating() throws {
      let (screen, _) = open(
        NewSessionViewState(catalog: .loaded(Self.catalog), phase: .creating))
      defer { screen.close() }
      #expect(try screen.shows("Creating the session"))
      #expect(try !action("Create", in: screen).isEnabled)
      #expect(try !action("Cancel", in: screen).isEnabled)
      try screen.clickEveryButton()
      #expect(log.created.isEmpty)
      #expect(log.events.isEmpty)
    }

    @Test("A rejection says why and can be tried again")
    func failedRequest() throws {
      let (screen, _) = open(
        NewSessionViewState(catalog: .loaded(Self.catalog), phase: .failed(message: "Refused")))
      defer { screen.close() }
      #expect(try screen.shows("Refused"))
      try tapCreate(screen)
      #expect(log.created.count == 1)
    }

    @Test("An uncertain result blocks another until the user has checked")
    func uncertain() async throws {
      let (screen, model) = open(
        NewSessionViewState(catalog: .loaded(Self.catalog), phase: .uncertain(message: "Lost it")))
      defer { screen.close() }
      #expect(try screen.shows("Lost it"))
      #expect(try screen.shows("I Checked Sessions, Allow Another"))
      // It's the form's last row, below the fold of a sheet this size.
      screen.scrollToEnd()
      try expectCreateDisabled(screen)
      try screen.clickElement("creation-acknowledge-uncertain")
      #expect(log.events == ["cancel", "acknowledge"])
      model.state.phase = .editing
      await screen.settleTasks()
      try tapCreate(screen)
      #expect(log.created.count == 1)
    }

    @Test("With no way to acknowledge, an uncertain result only says so")
    func uncertainNoAcknowledge() throws {
      let (screen, _) = open(
        NewSessionViewState(catalog: .loaded(Self.catalog), phase: .uncertain(message: "Lost it")),
        acknowledge: false)
      defer { screen.close() }
      #expect(try !screen.shows("I Checked Sessions, Allow Another"))
    }
  }
#endif
