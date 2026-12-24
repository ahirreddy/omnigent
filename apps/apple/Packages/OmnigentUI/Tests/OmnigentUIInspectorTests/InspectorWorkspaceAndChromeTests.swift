import enum OmnigentCoreFFI.RowRole
import enum OmnigentCoreFFI.TurnStatus
import struct OmnigentCoreFFI.Activity
import struct OmnigentCoreFFI.DetailSection
import struct OmnigentCoreFFI.EventSection
import struct OmnigentCoreFFI.SessionHeader
import struct OmnigentCoreFFI.SessionSettings
import Foundation
import OmnigentPlatform
import Testing

@testable import OmnigentUIComponents

#if os(macOS)
  import AppKit
  import Observation
  import OmnigentCoreFFI
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentWorkspaceUI

  @testable import OmnigentUITestSupport
#endif

@Suite("Inspector cross-platform rules: defaults, status line and section reading")
struct InspectorCrossPlatformRulesTests {
  @Test("Open panel default shows only as a column, never as a sheet over chat")
  func opensOnlyAsColumn() {
    #expect(WorkspacePanelDefault.open.showsPanel(isSheet: false))
    #expect(!WorkspacePanelDefault.open.showsPanel(isSheet: true))
    #expect(!WorkspacePanelDefault.collapsed.showsPanel(isSheet: false))
  }

  @Test("Session status line prioritizes waiting requests, failures, running tasks, and changed files")
  func statusLinePriority() {
    func state(
      _ status: TurnStatus = .idle, readOnly: Bool = false, failure: String? = nil,
      rows: [OmnigentUIComponents.Row] = [], decisions: [OmnigentUIComponents.DecisionCard] = [],
      sections: [EventSection] = []
    ) -> ConversationViewState {
      ConversationViewState(
        header: SessionHeader(
          id: "s", title: "S", status: status, readOnly: readOnly, failureMessage: failure),
        rows: rows, decisions: decisions, sections: sections)
    }

    #expect(SessionStatusLine(state()).kind == .ready)
    let card = PreviewData.subagentCommand
    var other = card
    other.id = "other"
    #expect(
      SessionStatusLine(state(decisions: [card])).text == "Waiting for you \u{00B7} 1 request")
    #expect(
      SessionStatusLine(state(readOnly: true, decisions: [card, other])).text
        == "Waiting for a response \u{00B7} 2 requests")

    var answered = state(decisions: [card])
    answered.decisionPhases[card.id] = .answered(summary: "Yes")
    #expect(SessionStatusLine(answered).kind == .ready)
    answered.decisionPhases[card.id] = .failed(message: "No")
    #expect(SessionStatusLine(answered).kind == .waiting)

    #expect(SessionStatusLine(state(.needsResponse)).text == "Waiting for you")
    #expect(SessionStatusLine(state(failure: "Out of memory")).text == "Failed \u{00B7} Out of memory")

    let todos = EventSection(
      id: "todos", title: "Plan", summary: "",
      details: [
        DetailSection(id: "1", title: "Completed: a", text: "Old"),
        DetailSection(id: "2", title: "In progress: b", text: "Writing tests"),
      ])
    #expect(SessionStatusLine(state(.running, sections: [todos])).text == "Running \u{00B7} Writing tests")

    let user = Row(id: "u", role: .user, text: "hi")
    let assistant = Row(id: "a", role: .assistant, text: "hello")
    let files = [
      EventSection(id: "files-a", title: "", summary: "1 file in repo"),
      EventSection(id: "files-b", title: "", summary: "3 files in other"),
    ]
    #expect(
      SessionStatusLine(state(rows: [user, assistant], sections: files)).text
        == "Finished \u{00B7} 4 files changed")
    let stopped = Row(id: "a", role: .assistant, text: "hel", interrupted: true)
    #expect(SessionStatusLine(state(rows: [user, stopped])).text == "Stopped")
  }

  @Test("Section reading parses todo states, usage fractions, and viewer states")
  func sectionReading() {
    let todoSection = EventSection(
      id: "todos", title: "", summary: "",
      details: [
        DetailSection(id: "a", title: "Completed: x", text: "One"),
        DetailSection(id: "b", title: "In Progress: x", text: "Two"),
        DetailSection(id: "c", title: "Pending: x", text: "Three"),
      ])
    #expect(SectionReading.todos(todoSection).map(\.state) == [.completed, .inProgress, .pending])

    let usageSection = EventSection(
      id: "usage", title: "", summary: "",
      details: [
        DetailSection(id: "context_tokens", title: "", text: "500"),
        DetailSection(id: "context_window", title: "", text: "1000"),
        DetailSection(id: "total_cost_usd", title: "", text: "1.25"),
        DetailSection(id: "usage_by_model", title: "", text: "opus: 1\nsonnet: 2"),
      ])
    let usage = SectionReading.usage(usageSection)
    #expect(usage.fraction == 0.5 && usage.totalCost == 1.25 && usage.byModel == ["opus: 1", "sonnet: 2"])
    #expect(SectionReading.Usage(contextTokens: 9, contextWindow: 5, byModel: []).fraction == 1)
    #expect(SectionReading.Usage(contextTokens: 5, contextWindow: 0, byModel: []).fraction == nil)
  }
}

#if os(macOS)
  @MainActor
  @Observable
  private final class WorkspaceHost {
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

  private struct WorkspacePanelHarness {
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

  private final class WorkspacePanelSurface: NativeSlot {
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

  private extension ConversationViewState {
    static var inspectorSample: ConversationViewState {
      ConversationViewState(
        header: SessionHeader(id: "s", title: "Session", status: .idle),
        rows: [], decisions: [], sections: [])
    }
  }

  @MainActor
  private func workspacePanel(
    _ host: WorkspaceHost, state: ConversationViewState = .inspectorSample,
    width: CGFloat = 700, slots: @escaping (WorkspaceHost) -> WorkspaceSlots = { _ in .filled }
  ) -> OffscreenWindow<NSView> {
    OffscreenWindow(
      WorkspacePanelHarness(host: host, state: state, slots: slots).makeView(in: .init()),
      width: width, height: 500)
  }

  @MainActor
  private func slotsWithDocuments(_ host: WorkspaceHost) -> WorkspaceSlots {
    var slots = WorkspaceSlots.filled
    slots.documents = host.documents
    return slots
  }

  private extension OffscreenWindow {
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
      try click(frames[index].center)
    }

    var inspectorMenus: [NSPopUpButton] {
      allViews.compactMap { $0 as? NSPopUpButton }.filter {
        ["inspector-select-panel", "inspector-open-new"].contains($0.accessibilityIdentifier())
      }
    }

    var inspectorFullScreen: NSButton? {
      allViews.compactMap { $0 as? NSButton }.first {
        $0.accessibilityIdentifier() == "inspector-full-screen"
      }
    }

    var sideColumnCollapsed: Bool {
      let splitView = allViews.lazy.compactMap { $0 as? NSSplitView }.first
      let controller = splitView?.delegate as? NSSplitViewController
      return controller?.splitViewItems.last?.isCollapsed ?? false
    }
  }

  @Suite("Inspector workspace tabs and integration", .serialized)
  @MainActor
  struct InspectorWorkspaceTests {
    @Test("Toolbar switches tabs, applies fallbacks without slots, and drops unavailable Search")
    func tabsAndFallbacks() async throws {
      let host = WorkspaceHost()
      let screen = workspacePanel(host)
      defer { screen.close() }
      for (tab, position): (InspectorTab, Int) in [(.changes, 1), (.agents, 3), (.search, 5), (.files, 0)] {
        try screen.clickInspectorControl(at: position)
        await screen.settleTasks()
        #expect(host.tab == tab)
        #expect(try screen.shows("\(tab.rawValue) slot"))
      }

      let fallbackHost = WorkspaceHost()
      let fallback = workspacePanel(fallbackHost, slots: { _ in WorkspaceSlots() })
      defer { fallback.close() }
      #expect(try fallback.shows("The session's files appear here when its host is connected."))
      #expect(fallback.inspectorControlFrames.count == 6, "no Search tab")
      try fallback.clickInspectorControl(at: 1)
      await fallback.settleTasks()
      #expect(try fallback.shows("No changes"))
      try fallback.clickInspectorControl(at: 4)
      await fallback.settleTasks()
      #expect(try fallback.shows("Status"))

      let noSearchHost = WorkspaceHost()
      noSearchHost.tab = .search
      let noSearch = workspacePanel(
        noSearchHost,
        slots: { _ in
          WorkspaceSlots(files: contentLabel("files slot", font: .systemFont(ofSize: 14)))
        })
      defer { noSearch.close() }
      #expect(try noSearch.shows("files slot") && !noSearch.shows("Search"))
    }

    @Test("Hidden workspace files fall back to permitted tabs while allowing linked child documents")
    func hiddenWorkspaceAndLinkedDocs() async throws {
      let host = WorkspaceHost()
      host.tab = .pullRequests
      host.selectedDocument = "one"
      let hidden = workspacePanel(
        host,
        slots: { host in
          var slots = slotsWithDocuments(host)
          slots.showsWorkspaceFiles = false
          return slots
        })
      defer { hidden.close() }
      #expect(try hidden.shows("agents slot") && !hidden.shows("viewer of one"))
      try hidden.clickInspectorControl(at: 1)
      await hidden.settleTasks()
      #expect(try host.tab == .info && hidden.shows("Status"))

      let linkedHost = WorkspaceHost()
      linkedHost.selectedDocument = "two"
      let linked = workspacePanel(
        linkedHost,
        slots: { host in
          var slots = WorkspaceSlots()
          slots.showsWorkspaceFiles = false
          slots.linkedDocuments = host.documents
          return slots
        })
      defer { linked.close() }
      #expect(try linked.shows("viewer of two") && !linked.shows("Files"))
    }

    @Test("Open document replaces active tab, file chips switch/close, and Pull Requests refreshes on show")
    func documentsAndPullRequestsSlot() async throws {
      let host = WorkspaceHost()
      host.selectedDocument = "two"
      let screen = workspacePanel(host, slots: slotsWithDocuments)
      defer { screen.close() }
      #expect(try screen.shows("viewer of two") && !screen.shows("files slot"))
      try screen.clickInspectorControl(at: 1)
      await screen.settleTasks()
      #expect(host.calls == ["show panel"] && host.tab == .changes && host.selectedDocument == nil)

      let chip = try #require(
        screen.drawnViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == "inspector-document-two"
        })
      chip.performClick(nil)
      await screen.settleTasks()
      #expect(try screen.shows("viewer of two"))
      let closeOne = try #require(
        screen.drawnViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == "inspector-close-document-one"
        })
      closeOne.performClick(nil)
      await screen.settleTasks()
      #expect(host.calls == ["show panel", "select two", "close one"])

      let prHost = WorkspaceHost()
      prHost.tab = .pullRequests
      let prScreen = workspacePanel(
        prHost,
        slots: { host in
          WorkspaceSlots(
            pullRequests: .loaded([], synced: false),
            refreshPullRequests: { host.calls.append("refresh") })
        })
      defer { prScreen.close() }
      try await Task.sleep(for: .milliseconds(30))
      prScreen.settle(0.05)
      #expect(prHost.calls == ["refresh"])
    }

    @Test("Tab labels carry counts, Tasks tab follows slot visibility, and Search slot mounts or swaps")
    func tabCountsAndSearchSlot() async throws {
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
      let pr = PullRequestSummary(
        id: "1", number: 1, title: "T", repo: "r", url: "https://example.test/1", status: .open)
      var state = ConversationViewState.inspectorSample
      state.sections = [files] + children
      state.pullRequests = [pr]
      let labels = InspectorTabLabels(state: state, slots: WorkspaceSlots())
      #expect(labels.label(for: .changes) == "Changes (2)")
      #expect(labels.label(for: .agents) == "Agents (1/2)")
      #expect(labels.label(for: .pullRequests) == "Pull Requests (1)")

      var withTasks = WorkspaceSlots()
      withTasks.tasks = TasksSlot { TasksPanelContent(state: .empty) }
      #expect(InspectorTab.shown(withTasks).firstIndex(of: .tasks) == 3)
      withTasks.tasks?.isShown = { false }
      #expect(!InspectorTab.shown(withTasks).contains(.tasks))

      let source = SampleWorkspaceDataSource()
      let model = ContentSearchModel(source: source)
      let host = WorkspaceHost()
      host.tab = .search
      let nativeSearch = workspacePanel(host) { _ in
        var slots = WorkspaceSlots.filled
        slots.setContentSearch(
          ContentSearchPanel(model: model, source: source, actions: .none, onOpen: { _ in }))
        return slots
      }
      defer { nativeSearch.close() }
      #expect(nativeSearch.allViews.contains { $0 is MacContentSearchView })

      let customSearch = workspacePanel(host) { _ in
        var slots = WorkspaceSlots.filled
        slots.setContentSearch(
          ContentSearchPanel(model: model, source: source, actions: .none, onOpen: { _ in }))
        slots.search = contentLabel("Custom search", font: .systemFont(ofSize: 14))
        return slots
      }
      defer { customSearch.close() }
      #expect(try customSearch.shows("Custom search"))
      #expect(!customSearch.allViews.contains { $0 is MacContentSearchView })
    }
  }

  @Suite("Inspector chrome, presentation and shortcuts", .serialized)
  @MainActor
  struct InspectorChromeAndPresentationTests {
    @MainActor
    private final class PanelChoice {
      var isShown: Bool
      var writes = 0
      init(_ isShown: Bool) { self.isShown = isShown }
      var binding: NativeValue<Bool> {
        NativeValue(
          get: { self.isShown },
          set: {
            self.writes += 1
            self.isShown = $0
          })
      }
    }

    @Test("Open new menu respects dynamic enablement, panel picker switches documents/tabs, and full screen toggles")
    func menusAndFullScreen() async throws {
      let host = WorkspaceHost()
      let screen = workspacePanel(host) { host in
        var slots = slotsWithDocuments(host)
        slots.openNew = {
          [
            InspectorMenuSection(
              id: "open", title: "Heading",
              items: [
                InspectorMenuItem(id: "terminal", title: "Terminal", systemImage: "terminal") {
                  host.calls.append("terminal")
                },
                InspectorMenuItem(
                  id: "browser", title: "Browser", systemImage: "safari",
                  isEnabled: host.maximized
                ) { host.calls.append("browser") },
              ])
          ]
        }
        return slots
      }
      defer { screen.close() }

      let openNew = try #require(
        screen.inspectorMenus.first { $0.accessibilityIdentifier() == "inspector-open-new" })
      let menu = try screen.openMenu(openNew)
      #expect(menu.item(named: "Browser")?.isEnabled == false)
      try screen.choose("Terminal", in: menu)
      #expect(host.calls == ["terminal"])

      let fullScreen = try #require(screen.inspectorFullScreen)
      try screen.click(fullScreen)
      await screen.settleTasks()
      #expect(host.maximized && fullScreen.accessibilityLabel() == "Exit full screen")
      let updated = try screen.openMenu(openNew)
      #expect(updated.item(named: "Browser")?.isEnabled == true)
      try screen.choose("Browser", in: updated)
      #expect(host.calls == ["terminal", "browser"])

      let picker = try #require(
        screen.inspectorMenus.first { $0.accessibilityIdentifier() == "inspector-select-panel" })
      try screen.choose("/repo/two.swift", in: try screen.openMenu(picker))
      await screen.settleTasks()
      #expect(try screen.shows("viewer of two"))
      try screen.choose("Agents", in: try screen.openMenu(picker))
      await screen.settleTasks()
      #expect(host.tab == .agents && host.selectedDocument == nil)
    }

    @Test("Presentation toggles side column, covers on full screen, follows focused pane, and handles shortcuts")
    func presentationAndShortcuts() async throws {
      func makePresentation(
        _ host: WorkspaceHost, active: Bool = true, slots: WorkspaceSlots = .filled
      ) -> (WorkspaceInspectorPresentation, NSView) {
        let presentation = WorkspaceInspectorPresentation(
          state: ConversationViewState(header: .init(id: "s", title: "Session")),
          actions: ConversationActions(), slots: slots, isPresented: host.presentedBinding,
          tab: host.tabBinding, preferredWidth: .local(nil))
        var context = NativeViewContext()
        context.isActiveTabPane = active
        return (
          presentation,
          presentation.makeView(
            content: NSTextField(labelWithString: "conversation"), in: context)
        )
      }

      let first = WorkspaceHost()
      let second = WorkspaceHost()
      second.isPresented = false
      let (_, root) = makePresentation(first)
      let screen = OffscreenWindow(root, width: 1_000, height: 600)
      defer { screen.close() }
      #expect(try screen.shows("conversation") && screen.shows("files slot"))
      #expect(!screen.sideColumnCollapsed)

      let (secondPresentation, _) = makePresentation(second)
      secondPresentation.update(root, in: .init())
      await screen.settleTasks()
      #expect(screen.sideColumnCollapsed && first.isPresented)
      second.isPresented = true
      await screen.settleTasks()
      #expect(!screen.sideColumnCollapsed)

      let shortcutHost = WorkspaceHost()
      shortcutHost.isPresented = false
      shortcutHost.selectedDocument = "one"
      var slots = WorkspaceSlots.filled
      slots.documents = shortcutHost.documents
      let (_, shortcutView) = makePresentation(shortcutHost, slots: slots)
      let shortcutScreen = OffscreenWindow(shortcutView, width: 1_000, height: 600)
      defer { shortcutScreen.close() }
      try shortcutScreen.press(keyCode: 3, characters: "f", modifiers: [.command, .shift])
      #expect(shortcutHost.tab == .search && shortcutHost.isPresented)
      #expect(shortcutHost.calls == ["show panel"])
      try shortcutScreen.press(keyCode: 19, characters: "2", modifiers: [.command, .option])
      #expect(shortcutHost.tab == .changes)

      let inactiveHost = WorkspaceHost()
      inactiveHost.isPresented = false
      let (_, inactiveView) = makePresentation(inactiveHost, active: false)
      let inactiveScreen = OffscreenWindow(inactiveView, width: 1_000, height: 600)
      defer { inactiveScreen.close() }
      try inactiveScreen.press(keyCode: 3, characters: "f", modifiers: [.command, .shift])
      try inactiveScreen.press(keyCode: 19, characters: "2", modifiers: [.command, .option])
      #expect(!inactiveHost.isPresented && inactiveHost.tab == .files)
    }

    @Test("Column relay ignores stale reports across switches and Escape exits full screen only outside editable text")
    func relayAndFullScreenEscape() {
      let relay = InspectorColumnRelay()
      let (first, next) = (PanelChoice(true), PanelChoice(false))
      relay.hand(first.binding)
      relay.isPresented = false
      #expect(!first.isShown && first.writes == 1)
      first.isShown = true
      relay.hand(first.binding)
      relay.hand(next.binding)
      relay.isPresented = true
      #expect(!next.isShown && next.writes == 0)

      let watcher = FullScreenEscapeWatcher.WatcherView()
      let exits = EditedValue(0)
      watcher.exit = { exits.value += 1 }
      let escape = FullScreenEscapeWatcher.WatcherView.escapeKeyCode
      #expect(!watcher.handle(keyCode: escape, modifiers: [], responder: nil))
      watcher.isActive = true
      let editor = NSTextView()
      #expect(!watcher.handle(keyCode: escape, modifiers: [], responder: editor))
      editor.isEditable = false
      #expect(watcher.handle(keyCode: escape, modifiers: [], responder: editor))
      #expect(!watcher.handle(keyCode: escape, modifiers: .command, responder: nil))
      #expect(exits.value == 1)
    }
  }

  @Suite("Inspector session info, panels and plan accordion", .serialized)
  @MainActor
  struct InspectorSessionAndPlanTests {
    private func inspectorPanel(
      _ sections: [EventSection] = [], settings: SessionSettings? = nil, failure: String? = nil,
      rows: [OmnigentUIComponents.Row] = [], actions: ConversationActions = ConversationActions()
    ) -> OffscreenWindow<NSView> {
      SystemSideEffects.reset()
      let state = ConversationViewState(
        header: SessionHeader(id: "sess-1", title: "S", failureMessage: failure, settings: settings),
        rows: rows, sections: sections)
      return OffscreenWindow(
        SessionInspectorView(state: state, actions: actions).makeView(), width: 500, height: 1_100)
    }

    @Test("Session inspector hides empty sections, copies ID, renders settings/usage/failure/viewers, and opens subagents")
    func sessionPanelAndSections() throws {
      let empty = inspectorPanel()
      defer { empty.close() }
      #expect(try empty.shows("sess-1") && !empty.shows("Harness") && !empty.shows("Usage"))
      let copy = try #require(empty.allViews.compactMap { $0 as? MacToolCopyButton }.first)
      try empty.click(copy)
      #expect(SystemSideEffects.pasteboard.string(forType: .string) == "sess-1")

      var opened: [String] = []
      var actions = ConversationActions()
      actions.openSession = { opened.append($0) }
      let full = inspectorPanel(
        [
          EventSection(
            id: "files-a", title: "Files", summary: "2 files in repo",
            details: [
              DetailSection(id: "1", title: "src/new.swift", text: "added"),
              DetailSection(id: "2", title: "src/edit.swift", text: "modified"),
            ]),
          EventSection(id: "child-a", title: "Tester", summary: "Running", sessionId: "child-1"),
          EventSection(
            id: "usage", title: "Usage", summary: "",
            details: [
              DetailSection(id: "context_tokens", title: "", text: "500"),
              DetailSection(id: "context_window", title: "", text: "1000"),
              DetailSection(id: "total_cost_usd", title: "", text: "1.5"),
            ]),
          EventSection(
            id: "details", title: "Detailed", summary: "More",
            details: [DetailSection(id: "d", title: "Inner", text: "Inner text")]),
        ],
        settings: SessionSettings(
          harness: "claude", baseModel: "opus", reasoningEffort: .value(value: "high"),
          hostOnline: true, runnerOnline: false, routingMode: "fast"),
        failure: "Out of memory",
        rows: [
          Row(
            id: "b", role: .tool,
            activity: Activity(
              kind: .clientTask, title: "Stopped", status: "completed",
              details: [DetailSection(id: "d", title: "Log", text: "Task finished")]),
            isActivityOnly: true)
        ],
        actions: actions)
      defer { full.close() }

      for text in ["opus", "High", "Fast", "Out of memory", "500 of 1,000 context tokens", "$1.50"] {
        #expect(try full.shows(text), "\(text)")
      }
      let subagent = try #require(
        full.allViews.compactMap { $0 as? MacInspectorResourceButton }.first {
          $0.accessibilityIdentifier() == "inspector-section-child-a"
        })
      try full.click(subagent)
      #expect(opened == ["child-1"])

      let other = try #require(
        full.allViews.compactMap { $0 as? MacInspectorResourceCell }.map(\.button).first {
          $0.accessibilityLabel() == "Detailed, More"
        })
      #expect(try !full.shows("Inner text"))
      try full.click(other)
      full.settle(0.1)
      #expect(try full.shows("Inner text"))

      let lifecycle = try #require(
        full.allViews.compactMap { $0 as? MacPressButton }.first {
          $0.accessibilityIdentifier() == "inspector-lifecycle"
        })
      try full.click(lifecycle)
      full.settle(0.1)
      let toggle = try #require(
        full.allViews.compactMap { $0 as? MacInspectorResourceButton }.first {
          $0.accessibilityIdentifier() == "activity-toggle-b"
        })
      try full.click(toggle)
      full.settle(0.1)
      #expect(try full.shows("Task finished"))
    }

    @Test("Fallback changes/agents panels and PlanAccordion toggle cleanly")
    func fallbackPanelsAndPlanAccordion() throws {
      var opened: [String] = []
      let parentScreen = OffscreenWindow(
        AgentsPanel(
          state: ConversationViewState(
            header: SessionHeader(id: "s", title: "S", settings: SessionSettings(parentId: "parent")))
        ) { opened.append($0) }.makeView(), width: 400, height: 500)
      defer { parentScreen.close() }
      #expect(try parentScreen.shows("Parent session"))
      try parentScreen.clickControl(at: parentScreen.controlFrames.count - 1)
      #expect(opened == ["parent"])

      let plan = EventSection(
        id: "todos", title: "Plan", summary: "",
        details: [
          DetailSection(id: "1", title: "Completed: first", text: "Read the code"),
          DetailSection(id: "2", title: "In progress: second", text: "Write the test"),
          DetailSection(id: "3", title: "Pending: third", text: "Ship it"),
        ])
      let accordion = OffscreenWindow(
        PlanAccordion(section: plan).makeView(in: .init()), width: 600, height: 400)
      defer { accordion.close() }
      #expect(try accordion.shows("Plan \u{00B7} 1 of 3 done") && accordion.shows("Write the test"))
      #expect(try !accordion.shows("Ship it"))
      try accordion.clickControl(at: 0)
      #expect(try accordion.shows("Read the code") && accordion.shows("Ship it"))
      try accordion.clickControl(at: 0)
      accordion.settle(0.3)
      #expect(try !accordion.shows("Ship it"))

      var emptyPlan = plan
      emptyPlan.details = []
      let emptyAccordion = OffscreenWindow(
        PlanAccordion(section: emptyPlan).makeView(in: .init()), width: 600, height: 400)
      defer { emptyAccordion.close() }
      #expect(try emptyAccordion.shows("Plan \u{00B7} 0 of 0 done"))
    }
  }
#endif
