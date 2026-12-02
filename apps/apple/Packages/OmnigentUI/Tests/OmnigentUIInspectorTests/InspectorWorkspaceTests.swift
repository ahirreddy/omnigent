#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import SwiftUI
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

    var tabBinding: Binding<InspectorTab> {
      Binding(get: { self.tab }, set: { self.tab = $0 })
    }

    var maximizedBinding: Binding<Bool> {
      Binding(get: { self.maximized }, set: { self.maximized = $0 })
    }

    var presentedBinding: Binding<Bool> {
      Binding(get: { self.isPresented }, set: { self.isPresented = $0 })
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
        content: AnyView(Text("viewer of \(selectedDocument ?? "-")")))
    }
  }

  struct WorkspacePanelHarness: View {
    let host: WorkspaceHost
    let state: ConversationViewState
    let slots: (WorkspaceHost) -> WorkspaceSlots
    var hasMaximize = true

    var body: some View {
      WorkspaceInspector(
        state: state, actions: ConversationActions(), slots: slots(host), tab: host.tabBinding,
        maximized: hasMaximize ? host.maximizedBinding : nil)
    }
  }

  @MainActor
  func workspacePanel(
    _ host: WorkspaceHost, state: ConversationViewState = .inspectorSample,
    width: CGFloat = 700, slots: @escaping (WorkspaceHost) -> WorkspaceSlots = { _ in .filled }
  ) -> OffscreenWindow<AnyView> {
    OffscreenWindow(
      AnyView(WorkspacePanelHarness(host: host, state: state, slots: slots)), width: width,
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
      controlFrames(including: {
        $0 is NSButton && $0.accessibilityIdentifier().hasPrefix("inspector-tab-")
      })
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
    @Test("Each tab shows its content under a heading with its name")
    func clickingTabs() throws {
      let host = WorkspaceHost()
      let screen = workspacePanel(host)
      defer { screen.close() }
      let positions: [(tab: InspectorTab, position: Int)] = [
        (.changes, 1), (.agents, 3), (.search, 5), (.files, 0),
      ]
      for (tab, position) in positions {
        try screen.clickInspectorControl(at: position)
        #expect(host.tab == tab)
        #expect(try screen.shows(tab.title))
        #expect(try screen.shows("\(tab.rawValue) slot"))
      }
      #expect(try !screen.shows("agents slot"))
    }

    @Test("A hidden workspace selection and its open document fall back to a permitted tab")
    func hiddenWorkspace() throws {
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
    func fallbacks() throws {
      let host = WorkspaceHost()
      let screen = workspacePanel(host, slots: { _ in WorkspaceSlots() })
      defer { screen.close() }
      #expect(try screen.shows("The session's files appear here when its host is connected."))
      // The Search tab isn't offered: Files, Changes, PRs, Agents, Info and the full screen button.
      #expect(screen.inspectorControlFrames.count == 6)
      try screen.clickInspectorControl(at: 1)
      #expect(try !screen.shows("The session's files appear here when its host is connected."))
      #expect(try screen.shows("No changes"))
      try screen.clickInspectorControl(at: 2)
      #expect(try screen.shows("Pull requests created or worked on in this session appear here."))
      try screen.clickInspectorControl(at: 3)
      #expect(try screen.shows("Sub-agents this session starts appear here."))
      try screen.clickInspectorControl(at: 4)
      #expect(try screen.shows("Status"))
    }

    @Test("A remembered Search tab shows Files on a server without search")
    func searchFallsBack() throws {
      let host = WorkspaceHost()
      host.tab = .search
      let screen = workspacePanel(
        host, slots: { _ in WorkspaceSlots(files: AnyView(Text("files slot"))) })
      defer { screen.close() }
      #expect(try screen.shows("files slot"))
      #expect(try !screen.shows("Search"))
    }

    @Test("A narrow panel shows symbols instead of titles, and they still switch tabs")
    func narrowTabs() throws {
      let host = WorkspaceHost()
      let screen = workspacePanel(host, width: 240)
      defer { screen.close() }
      // The titled bar needs 66 points for Changes; each symbol needs about 30.
      #expect(screen.inspectorControlFrames[1].width < 40)
      #expect(screen.inspectorControlFrames.allSatisfy { $0.maxX <= 240 })
      try screen.clickInspectorControl(at: 1)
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
    func documentReplacesTab() throws {
      let host = WorkspaceHost()
      host.selectedDocument = "two"
      let screen = workspacePanel(host, slots: slotsWithDocuments)
      defer { screen.close() }
      #expect(try screen.shows("viewer of two"))
      #expect(try !screen.shows("files slot"))
      // Only the tab bar's Files is left: the heading is gone.
      let filesLines = try screen.shownText().filter { $0 == "Files" }
      #expect(filesLines.count == 1)
      let filesButton = try #require(
        screen.allViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == "inspector-tab-files"
        })
      #expect(filesButton.title == "Files")
      #expect(!filesButton.isAccessibilitySelected())
      try screen.clickInspectorControl(at: 1)
      #expect(host.calls == ["show panel"])
      #expect(host.tab == .changes)
      #expect(host.selectedDocument == nil)
      #expect(try screen.shows("changes slot"))
    }

    @Test("The column layout gives the panel its width beside the content, or none without one")
    func columnLayout() throws {
      let both = OffscreenWindow(
        AnyView(
          PanelColumnLayout {
            Button("content") {}.frame(maxWidth: .infinity, maxHeight: .infinity)
            Button("panel") {}.frame(maxWidth: .infinity, maxHeight: .infinity)
          }), width: 1_000, height: 300)
      defer { both.close() }
      let frames = both.controlFrames
      #expect(frames.count == 2)
      // Each button is centered in the column it was given.
      #expect(abs(frames[0].midX - (1_000 - PanelColumnLayout.panelWidth(in: 1_000)) / 2) < 1)
      #expect(abs(frames[1].midX - (1_000 - PanelColumnLayout.panelWidth(in: 1_000) / 2)) < 1)

      let alone = OffscreenWindow(
        AnyView(PanelColumnLayout { Button("content") {}.frame(maxWidth: .infinity) }),
        width: 1_000,
        height: 300)
      defer { alone.close() }
      #expect(abs(try #require(alone.controlFrames.first).midX - 500) < 1)
      // An empty layout takes the space and places nothing.
      let empty = OffscreenWindow(AnyView(PanelColumnLayout {}), width: 300, height: 300)
      defer { empty.close() }
      #expect(empty.controlFrames.isEmpty)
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
