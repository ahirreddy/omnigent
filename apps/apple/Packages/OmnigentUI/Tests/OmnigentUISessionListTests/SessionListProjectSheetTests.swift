#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @Suite("Sidebar: project sheets, header and markers", .serialized)
  @MainActor
  struct SessionListProjectSheetTests {
    private let work = SessionProject(
      id: "p1", name: "Work", sessionIds: ["beta"], icon: "\u{1F680}")
    private let home = SessionProject(id: "p2", name: "Home", sessionIds: [])
    private let workRow = 8

    private func spy() -> SidebarSpy {
      var state = SidebarFixture.state
      state.projects = [work, home]
      state.projectSort = .alphabetical
      return SidebarSpy(state)
    }

    private func expanded() -> String? {
      UserDefaults.standard.string(forKey: SidebarNavigationOrder.expandedProjectsKey)
    }

    @Test("a folder or section's marker is its sessions' strongest state")
    func strongest() {
      func summary(_ id: String, _ attention: SessionAttentionState) -> SessionSummary {
        SessionSummary(id: id, title: id, attention: attention)
      }
      func marker(
        _ sessions: [SessionSummary], unread: Set<String> = [], counts: [String: Int] = [:],
        info: [String: SessionRowInfo] = [:]
      ) -> SidebarMarker? {
        let state = SidebarViewState(
          list: SessionListViewState(
            sessions: sessions, unreadIds: unread, attentionCounts: counts),
          rowInfo: info)
        return SidebarMarker.strongest(sessions.map(state.rowContent))
      }
      let needs = summary("n", .needsYou)
      let working = summary("w", .working)
      let failed = summary("f", .failed)
      let idle = summary("i", .idle)
      #expect(marker([idle]) == nil)
      #expect(marker([]) == nil)
      #expect(marker([summary("u", .unread)]) == .unread)
      #expect(marker([idle], unread: ["i"]) == .unread)
      #expect(marker([idle], info: ["i": SessionRowInfo(isDisconnected: true)]) == .disconnected)
      var stopped = SessionRowInfo(isDisconnected: true)
      stopped.isSandboxOff = true
      #expect(marker([idle], info: ["i": stopped]) == .sandboxOff)
      #expect(marker([failed], info: ["f": stopped]) == .failed)
      #expect(marker([idle, summary("u", .unread)], info: ["i": stopped]) == .unread)
      #expect(marker([failed, idle]) == .failed)
      #expect(marker([needs, working, failed]) == .needsYou(requests: 1))
      #expect(marker([needs, summary("m", .needsYou)], counts: ["m": 3]) == .needsYou(requests: 4))
      #expect(marker([working, idle]) == .working)
      var background = SessionRowInfo()
      background.backgroundOnly = true
      #expect(marker([working], info: ["w": background]) == .background)
      #expect(marker([working], unread: ["w"], info: ["w": background]) == .unread)
      #expect(marker([working], unread: ["w"]) == .working)
    }

    @Test("every marker draws differently")
    func markerViews() throws {
      var pictures: Set<Data> = []
      let markers: [SidebarMarker] = [
        .needsYou(requests: 1), .needsYou(requests: 3), .background, .failed, .disconnected,
        .sandboxOff, .unread,
      ]
      for marker in markers {
        let rendered = try RenderSupport.render(
          SidebarMarkerView(marker: marker).makeView(), width: 120, height: 30, scheme: .light,
          layout: .regular)
        pictures.insert(try #require(rendered.image.representation(using: .png, properties: [:])))
      }
      #expect(pictures.count == markers.count)
      #expect(
        SidebarMarker.sandboxOff.disconnectedTint(contrast: .increased)
          == SidebarMarker.disconnected.disconnectedTint(contrast: .increased))
      _ = try RenderSupport.render(
        SidebarMarkerView(marker: .working).makeView(), width: 120, height: 30, scheme: .light,
        layout: .regular)
    }

    @Test("the Projects header's menu offers what would do something")
    func headerMenu() throws {
      let spy = spy()
      let screen = OffscreenWindow(SidebarHarness(spy: spy), width: 300, height: 800)
      defer { screen.close() }
      let menu = try screen.openMenu(try screen.headerAction("project-list-actions"))
      #expect(menu.item(named: "Expand all") != nil)
      #expect(menu.item(named: "Collapse all") == nil)
      #expect(menu.item(named: "Select sessions") != nil)
      try screen.choose("Expand all", in: menu)
      #expect(expanded() == "p1\np2")
      let open = try screen.openMenu(try screen.headerAction("project-list-actions"))
      #expect(open.item(named: "Expand all") == nil)
      try screen.choose("Collapse all", in: open)
      #expect(expanded()?.isEmpty == true)
      let sortChoices = try screen.openMenu(try screen.headerAction("project-list-actions"))
      let other = try #require(ProjectSort.allCases.first { $0 != .alphabetical })
      try screen.choose(other.title, in: sortChoices)
      #expect(spy.calls.contains("project sort \(other)"))
    }

    @Test("Select sessions from the Projects menu turns on selection")
    func headerSelect() throws {
      let spy = spy()
      let screen = OffscreenWindow(SidebarHarness(spy: spy), width: 300, height: 800)
      defer { screen.close() }
      let menu = try screen.openMenu(try screen.headerAction("project-list-actions"))
      try screen.choose("Select sessions", in: menu)
      // Selecting hides the Projects header's buttons.
      screen.settle()
      #expect(
        !screen.allViews.contains {
          $0.accessibilityIdentifier() == "project-list-actions" && !$0.isHiddenOrHasHiddenAncestor
        })
    }

    private func nameSheet(
      spy: SidebarSpy, prompt: ProjectPrompt, name: String
    ) -> OffscreenWindow<NSView> {
      let window = OffscreenWindow(NSView(), width: 500, height: 500)
      let forms = ProjectDialogs(
        prompt: .local(prompt), name: .local(name), confirmingDelete: .local(nil),
        actions: spy.actions)
      #expect(forms.present(in: NativeViewContext(view: window.host)))
      window.settle()
      return window
    }

    @Test("New project opens the sheet, with Create off until there's a name")
    func newProjectButton() async throws {
      let spy = spy()
      let screen = OffscreenWindow(SidebarHarness(spy: spy), width: 300, height: 800)
      defer { screen.close() }
      try screen.clickListElement("sidebar-new-project")
      #expect(screen.window.attachedSheet != nil)
      let fields = screen.allViews.compactMap { $0 as? NSTextField }.filter(\.isEditable)
      #expect(fields.count == 2)
      #expect(try !screen.projectButton("project-name-confirm").isEnabled)
      try screen.click(try #require(fields.first))
      try screen.type(" Side ")
      await screen.settleTasks()
      #expect(try screen.projectButton("project-name-confirm").isEnabled)
      try screen.click(try #require(fields.last))
      try screen.type("\u{1F680}\u{1F4A1}")
      try screen.click(screen.projectButton("project-name-confirm"))
      // The name is trimmed and the icon keeps the latest emoji.
      #expect(spy.calls == ["create Side \u{1F4A1} -"])
      #expect(screen.window.attachedSheet == nil)
    }

    @Test("Create trims the name, and files the session it was opened from")
    func createSubmits() throws {
      let spy = spy()
      let screen = nameSheet(
        spy: spy, prompt: .create(moving: SidebarFixture.beta), name: "  Side ")
      defer { screen.close() }
      try screen.click(screen.projectButton("project-name-confirm"))
      #expect(spy.calls == ["create Side - beta"])
      #expect(screen.window.attachedSheet == nil)
    }

    @Test("a name past the server's limit can't be created")
    func tooLong() throws {
      let spy = spy()
      let screen = nameSheet(
        spy: spy, prompt: .create(moving: nil), name: String(repeating: "x", count: 121))
      defer { screen.close() }
      #expect(try !screen.projectButton("project-name-confirm").isEnabled)
      try screen.click(screen.projectButton("Cancel"))
      #expect(spy.calls.isEmpty)
    }

    @Test("Rename project starts from the name and icon, and Remove icon clears it")
    func renameSheet() async throws {
      let spy = spy()
      let screen = OffscreenWindow(SidebarHarness(spy: spy), width: 300, height: 800)
      defer { screen.close() }
      try screen.choose(
        "Rename project\u{2026}", in: try #require(try screen.menu(ofRow: workRow)))
      let fields = screen.allViews.compactMap { $0 as? NSTextField }.filter(\.isEditable)
      #expect(fields.first?.stringValue == "Work")
      #expect(fields.last?.stringValue == "\u{1F680}")
      try screen.click(screen.projectButton("Remove icon"))
      await screen.settleTasks()
      #expect(fields.last?.stringValue.isEmpty == true)
      try screen.click(screen.projectButton("project-name-confirm"))
      #expect(spy.calls == ["rename project p1 Work -"])
    }

    @Test("Folder commands honor the disabled environment and the live Show All setting")
    func folderMenuState() throws {
      _ = NSApplication.shared
      let spy = spy()
      var allSessions = false
      let folder = ProjectMenu(
        project: work, projects: [work, home], sort: .recent, actions: spy.actions, rename: {},
        confirmDelete: {}, showAll: NativeValue(get: { allSessions }, set: { allSessions = $0 }))
      var disabled = NativeViewContext()
      disabled.isEnabled = false
      let inactive = folder.nativeMenu(in: disabled)
      #expect(inactive.items.allSatisfy { !$0.isEnabled })
      let move = try #require(inactive.item(withTitle: "Move")?.submenu)
      #expect(move.items.allSatisfy { !$0.isEnabled })
      let active = folder.nativeMenu(in: NativeViewContext())
      let toggle = try #require(active.item(withTitle: "Show All Sessions"))
      #expect(toggle.state == .off)
      active.performActionForItem(at: active.index(of: toggle))
      #expect(allSessions)
      #expect(
        folder.nativeMenu(in: NativeViewContext()).item(withTitle: "Show All Sessions")?.state
          == .on)
    }

    @Test("Cancel leaves the name sheet with nothing done")
    func cancelSheet() throws {
      let spy = spy()
      let screen = OffscreenWindow(SidebarHarness(spy: spy), width: 300, height: 800)
      defer { screen.close() }
      try screen.choose(
        "Rename project\u{2026}", in: try #require(try screen.menu(ofRow: workRow)))
      try screen.click(screen.projectButton("Cancel"))
      #expect(spy.calls.isEmpty)
      #expect(screen.window.attachedSheet == nil)
    }
  }

  extension OffscreenWindow {
    func projectButton(_ name: String) throws -> NSButton {
      try #require(
        allViews.compactMap { $0 as? NSButton }.first {
          !$0.isHiddenOrHasHiddenAncestor
            && ($0.accessibilityIdentifier() == name || $0.title == name
              || $0.accessibilityLabel() == name)
        })
    }
  }
#endif
