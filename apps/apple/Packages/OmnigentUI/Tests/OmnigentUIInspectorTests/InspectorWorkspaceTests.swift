#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import Observation
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  /// The state a host holds around the right panel, and what the panel asks it to do.
  @MainActor
  @Observable
  final class WorkspaceHost {
    var tab: InspectorTab = .files
    var maximized = false
    var isPresented = true
    var selectedDocument: String?
    var calls: [String] = []

    var tabBinding: NativeValue<InspectorTab> {
      NativeValue(get: { self.tab }, set: { self.tab = $0 })
    }

    var maximizedBinding: NativeValue<Bool> {
      NativeValue(get: { self.maximized }, set: { self.maximized = $0 })
    }

    var presentedBinding: NativeValue<Bool> {
      NativeValue(get: { self.isPresented }, set: { self.isPresented = $0 })
    }

    /// Two open files, with the viewer the shown one would have.
    var documents: InspectorDocuments {
      InspectorDocuments(
        tabs: [
          InspectorDocumentTab(
            id: "one", title: "one.swift", detail: "/repo/one.swift", systemImage: "doc"),
          InspectorDocumentTab(
            id: "two", title: "two.swift", detail: "/repo/two.swift", systemImage: "doc"),
        ],
        selected: selectedDocument,
        select: { [self] in
          calls.append("select \($0)")
          selectedDocument = $0
        },
        close: { [self] in calls.append("close \($0)") },
        showPanel: { [self] in
          calls.append("show panel")
          selectedDocument = nil
        },
        content: contentLabel("viewer of \(selectedDocument ?? "-")", font: .systemFont(ofSize: 14))
      )
    }
  }

  struct WorkspacePanelHarness {
    let host: WorkspaceHost
    let state: ConversationViewState
    let slots: (WorkspaceHost) -> WorkspaceSlots
    var hasMaximize = true

    func makeView(in context: NativeViewContext) -> WorkspacePanelSurface {
      let surface = WorkspacePanelSurface()
      surface.show(self, in: context)
      return surface
    }
  }

  final class WorkspacePanelSurface: NativeSlot {
    private let observation = NativeObservation()

    func show(_ model: WorkspacePanelHarness, in context: NativeViewContext) {
      observation.observe { [weak self] in
        guard let self else { return }
        let panel = WorkspaceInspector(
          state: model.state, actions: ConversationActions(), slots: model.slots(model.host),
          tab: model.host.tabBinding,
          maximized: model.hasMaximize ? model.host.maximizedBinding : nil)
        if let content {
          panel.update(content, in: context)
        } else {
          content = panel.makeView(in: context)
        }
      }
    }
  }

  @MainActor
  func workspacePanel(
    _ host: WorkspaceHost, state: ConversationViewState = .inspectorSample,
    width: CGFloat = 700, slots: @escaping (WorkspaceHost) -> WorkspaceSlots = { _ in .filled }
  ) -> OffscreenWindow<NSView> {
    OffscreenWindow(
      WorkspacePanelHarness(host: host, state: state, slots: slots).makeView(in: .init()),
      width: width,
      height: 500)
  }

  @MainActor
  func slotsWithDocuments(_ host: WorkspaceHost) -> WorkspaceSlots {
    var slots = WorkspaceSlots.filled
    slots.documents = host.documents
    return slots
  }

  extension OffscreenWindow {
    var inspectorControlFrames: [CGRect] {
      drawnViews.compactMap { view in
        let id = view.accessibilityIdentifier()
        guard view is NSButton, id.hasPrefix("inspector-tab-") || id == "inspector-full-screen"
        else { return nil }
        return view.convert(view.bounds, to: host)
      }.sorted { $0.minX < $1.minX }
    }

    func clickInspectorControl(at index: Int) throws {
      let frames = inspectorControlFrames
      try #require(frames.indices.contains(index))
      try click(CGPoint(x: frames[index].midX, y: frames[index].midY))
    }
  }

  @Suite("Inspector: the right panel's tabs", .serialized)
  @MainActor
  struct InspectorWorkspaceTests {
    @Test("The toolbar names the active panel without a separate heading")
    func clickingTabs() async throws {
      let host = WorkspaceHost()
      let screen = workspacePanel(host)
      defer { screen.close() }
      let header = try #require(
        screen.allViews.first { $0.accessibilityIdentifier() == "inspector-tabs" })
      let positions: [(tab: InspectorTab, position: Int)] = [
        (.changes, 1), (.agents, 3), (.search, 5), (.files, 0),
      ]
      for (tab, position) in positions {
        try screen.clickInspectorControl(at: position)
        await screen.settleTasks()
        #expect(host.tab == tab)
        #expect((header.accessibilityValue() as? String)?.hasPrefix(tab.title) == true)
        #expect(header.frame.height == 49)
        #expect(!screen.drawnViews.contains { $0.accessibilityRole()?.rawValue == "AXHeading" })
        #expect(try screen.shows("\(tab.rawValue) slot"))
      }
      #expect(try !screen.shows("agents slot"))
    }

    @Test("A hidden workspace selection and its open document fall back to a permitted tab")
    func hiddenWorkspace() async throws {
      let host = WorkspaceHost()
      host.tab = .pullRequests
      host.selectedDocument = "one"
      let screen = workspacePanel(
        host,
        slots: { host in
          var slots = slotsWithDocuments(host)
          slots.showsWorkspaceFiles = false
          return slots
        })
      defer { screen.close() }
      #expect(try screen.shows("agents slot"))
      #expect(try !screen.shows("viewer of one"))
      #expect(try !screen.shows("files slot"))
      try screen.clickInspectorControl(at: 1)
      await screen.settleTasks()
      #expect(host.tab == .info)
      #expect(try screen.shows("Status"))
    }

    @Test("A permitted linked child document can open with the parent's file tabs hidden")
    func permittedChildDocument() throws {
      let host = WorkspaceHost()
      host.selectedDocument = "two"
      let screen = workspacePanel(
        host,
        slots: { host in
          var slots = WorkspaceSlots()
          slots.showsWorkspaceFiles = false
          slots.linkedDocuments = host.documents
          return slots
        })
      defer { screen.close() }
      #expect(try screen.shows("viewer of two"))
      #expect(try !screen.shows("Files"))
    }

    @Test("Without content from the app, each tab has its own fallback")
    func fallbacks() async throws {
      let host = WorkspaceHost()
      let screen = workspacePanel(host, slots: { _ in WorkspaceSlots() })
      defer { screen.close() }
      #expect(try screen.shows("The session's files appear here when its host is connected."))
      // The Search tab isn't offered: Files, Changes, PRs, Agents, Info and the full screen button.
      #expect(screen.inspectorControlFrames.count == 6)
      try screen.clickInspectorControl(at: 1)
      await screen.settleTasks()
      #expect(try !screen.shows("The session's files appear here when its host is connected."))
      #expect(try screen.shows("No changes"))
      try screen.clickInspectorControl(at: 2)
      await screen.settleTasks()
      #expect(try screen.shows("Pull requests created or worked on in this session appear here."))
      try screen.clickInspectorControl(at: 3)
      await screen.settleTasks()
      #expect(try screen.shows("Sub-agents this session starts appear here."))
      try screen.clickInspectorControl(at: 4)
      await screen.settleTasks()
      #expect(try screen.shows("Status"))
    }

    @Test("A remembered Search tab shows Files on a server without search")
    func searchFallsBack() throws {
      let host = WorkspaceHost()
      host.tab = .search
      let screen = workspacePanel(
        host,
        slots: { _ in
          WorkspaceSlots(files: contentLabel("files slot", font: .systemFont(ofSize: 14)))
        })
      defer { screen.close() }
      #expect(try screen.shows("files slot"))
      #expect(try !screen.shows("Search"))
    }

    @Test("A narrow panel keeps the tools on one line and still switches tabs")
    func narrowTabs() async throws {
      let host = WorkspaceHost()
      let screen = workspacePanel(host, width: 240)
      defer { screen.close() }
      #expect(screen.inspectorControlFrames.count == 7)
      #expect(Set(screen.inspectorControlFrames.map(\.midY)).count == 1)
      #expect(screen.inspectorControlFrames.allSatisfy { $0.maxX <= 240 })
      try screen.clickInspectorControl(at: 1)
      await screen.settleTasks()
      #expect(host.tab == .changes)
      #expect(try screen.shows("changes slot"))
    }

    @Test("The Pull Requests tab reads what the app loaded, and refreshes when it shows")
    func pullRequestsSlot() async throws {
      let host = WorkspaceHost()
      host.tab = .pullRequests
      let screen = workspacePanel(
        host,
        slots: { host in
          WorkspaceSlots(
            pullRequests: .loaded([], synced: false),
            refreshPullRequests: { host.calls.append("refresh") })
        })
      defer { screen.close() }
      try await Task.sleep(for: .milliseconds(30))
      screen.settle(0.05)
      #expect(host.calls == ["refresh"])
    }

    @Test("Opening a file puts its viewer in place of the tab, with no heading or selected tab")
    func documentReplacesTab() async throws {
      let host = WorkspaceHost()
      host.selectedDocument = "two"
      let screen = workspacePanel(host, slots: slotsWithDocuments)
      defer { screen.close() }
      #expect(try screen.shows("viewer of two"))
      #expect(try !screen.shows("files slot"))
      let headings = screen.allViews.compactMap { $0 as? NSTextField }.filter {
        $0.accessibilityRole()?.rawValue == "AXHeading" && !$0.isHiddenOrHasHiddenAncestor
      }
      #expect(headings.isEmpty)
      let filesButton = try #require(
        screen.allViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == "inspector-tab-files"
        })
      #expect(filesButton.title == "Files")
      #expect(!filesButton.isAccessibilitySelected())
      try screen.clickInspectorControl(at: 1)
      await screen.settleTasks()
      #expect(host.calls == ["show panel"])
      #expect(host.tab == .changes)
      #expect(host.selectedDocument == nil)
      #expect(try screen.shows("changes slot"))
    }

    @Test("The column layout gives the panel its width beside the content, or none without one")
    func columnLayout() {
      let bounds = CGRect(x: 0, y: 0, width: 1_000, height: 300)
      let both = PanelColumnLayout.frames(in: bounds, presented: true, rtl: false)
      let width = PanelColumnLayout.panelWidth(in: bounds.width)
      #expect(both.content == CGRect(x: 0, y: 0, width: 1_000 - width, height: 300))
      #expect(both.panel == CGRect(x: 1_000 - width, y: 0, width: width, height: 300))
      let mirrored = PanelColumnLayout.frames(in: bounds, presented: true, rtl: true)
      #expect(mirrored.panel.minX == 0)
      #expect(mirrored.content.minX == width)
      let alone = PanelColumnLayout.frames(in: bounds, presented: false, rtl: false)
      #expect(alone.content == bounds)
      #expect(alone.panel.isEmpty)
      let empty = PanelColumnLayout.frames(in: .zero, presented: true, rtl: false)
      #expect(empty.content.isEmpty && empty.panel.isEmpty)
    }

    @Test("Tab labels carry their counts, and only when there's something to count")
    func labels() {
      let files = EventSection(
        id: "files-1", title: "Files", summary: "",
        details: [
          DetailSection(id: "a", title: "a.swift", text: "M"),
          DetailSection(id: "b", title: "b.swift", text: "A"),
        ])
      let children = [
        PreviewData.childSection("1", title: "One", state: .working),
        PreviewData.childSection("2", title: "Two", state: .done),
      ]
      let pullRequest = PullRequestSummary(
        id: "1", number: 1, title: "T", repo: "r", url: "https://example.test/1", status: .open)
      var state = ConversationViewState.inspectorSample
      let otherFiles = EventSection(
        id: "files-2", title: "Files", summary: "",
        details: [DetailSection(id: "c", title: "c.swift", text: "D")])
      state.sections = [files, otherFiles] + children
      state.pullRequests = [pullRequest]
      let fromState = InspectorTabLabels(state: state, slots: WorkspaceSlots())
      #expect(fromState.label(for: .changes) == "Changes (3)")
      #expect(fromState.label(for: .agents) == "Agents (1/2)")
      #expect(fromState.label(for: .pullRequests) == "Pull Requests (1)")
      #expect(fromState.label(for: .files) == "Files")
      #expect(fromState.tabs == [.files, .changes, .pullRequests, .agents, .info])

      let empty = InspectorTabLabels(state: .inspectorSample, slots: WorkspaceSlots())
      #expect(empty.label(for: .changes) == "Changes")
      #expect(empty.label(for: .agents) == "Agents")
      #expect(empty.label(for: .pullRequests) == "Pull Requests")

      // The app's list wins over the conversation's, and an unfinished read counts nothing.
      let loaded = InspectorTabLabels(
        state: state,
        slots: WorkspaceSlots(pullRequests: .loaded([pullRequest, pullRequest], synced: true)))
      #expect(loaded.label(for: .pullRequests) == "Pull Requests (2)")
      let loading = InspectorTabLabels(state: state, slots: WorkspaceSlots(pullRequests: .loading))
      #expect(loading.label(for: .pullRequests) == "Pull Requests")
    }

    @Test("Each tab has a name, a short name for the bar, and a symbol of its own")
    func tabNames() {
      #expect(
        InspectorTab.allCases.map(\.title) == [
          "Files", "Changes", "Pull Requests", "Tasks", "Agents", "Info", "Search",
        ])
      #expect(InspectorTab.pullRequests.shortTitle == "PRs")
      #expect(InspectorTab.changes.shortTitle == "Changes")
      #expect(Set(InspectorTab.allCases.map(\.systemImage)).count == InspectorTab.allCases.count)
      #expect(InspectorTab.files.id == .files)
      #expect(!InspectorTab.shown(hasSearch: false).contains(.search))
      #expect(InspectorTab.shown(hasSearch: true).last == .search)
      #expect(!InspectorTab.shown(hasSearch: true).contains(.tasks), "no tasks, no tab")
      var withTasks = WorkspaceSlots()
      withTasks.tasks = TasksSlot { TasksPanelContent(state: .empty) }
      #expect(InspectorTab.shown(withTasks).contains(.tasks))
      withTasks.tasks?.isShown = { false }
      #expect(!InspectorTab.shown(withTasks).contains(.tasks), "read when the panel draws")
      withTasks.tasks?.isShown = { true }
      #expect(InspectorTab.shown(withTasks).firstIndex(of: .tasks) == 3, "after Pull Requests")
    }
  }

  extension ConversationViewState {
    /// A conversation with nothing in it.
    static var inspectorSample: ConversationViewState {
      ConversationViewState(
        header: SessionHeader(id: "s", title: "Session", status: .idle),
        rows: [], decisions: [], sections: [])
    }
  }
#endif
