#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @Suite("Inspector: the agents tree", .serialized)
  @MainActor
  struct InspectorAgentTreeTests {
    /// Root, one working child with a grandchild, and a settled child with a routed model.
    private let tree = AgentTreeState(
      nodes: [
        AgentTreeNode(
          id: "root", name: "Main", activity: .working, statusLabel: "Working", childCount: 2),
        AgentTreeNode(
          id: "child", parentID: "root", depth: 1, name: "Explorer", role: .explore,
          activity: .working, statusLabel: "Working", preview: "reading files", childCount: 1),
        AgentTreeNode(
          id: "grandchild", parentID: "child", depth: 2, name: "Reader", role: .docs,
          activity: .needsYou, statusLabel: "Needs you"),
        AgentTreeNode(
          id: "settled", parentID: "root", depth: 1, name: "Tester", role: .test, activity: .failed,
          statusLabel: "Failed", statusDetail: "tunnel closed", isSettled: true,
          routedModel: "fast-model"),
      ],
      currentID: "settled")

    private final class Log {
      var opened: [String] = []
      var refreshes = 0
    }

    private func panel(
      _ state: AgentTreeState, log: Log = Log(), canOpen: Bool = true, canRefresh: Bool = true
    ) -> OffscreenWindow<NSView> {
      var actions = AgentTreeActions()
      if canOpen { actions.open = { log.opened.append($0) } }
      if canRefresh { actions.refresh = { log.refreshes += 1 } }
      return OffscreenWindow(
        AgentTreePanel(state: state, actions: actions).makeView(), width: 500, height: 500)
    }

    private func button(_ id: String, in screen: OffscreenWindow<NSView>) throws -> NSButton {
      try #require(
        screen.allViews.compactMap { $0 as? NSButton }.first {
          !$0.isHiddenOrHasHiddenAncestor && $0.accessibilityIdentifier() == id
        })
    }

    private func showsRowText(_ text: String, in screen: OffscreenWindow<NSView>) -> Bool {
      screen.allViews.compactMap { $0 as? NSTextField }.contains {
        !$0.isHiddenOrHasHiddenAncestor && $0.stringValue == text
      }
    }

    @Test("Choosing an agent opens its chat; choosing the one on screen does nothing")
    func opensAgents() throws {
      let log = Log()
      let screen = panel(tree, log: log)
      defer { screen.close() }
      try screen.click(button("agents.child-child", in: screen))
      try screen.click(button("agents.child-grandchild", in: screen))
      try screen.click(button("agents.main", in: screen))
      #expect(log.opened == ["child", "grandchild", "root"])
      try screen.click(button("agents.child-settled", in: screen))
      #expect(log.opened == ["child", "grandchild", "root"])
    }

    @Test("The rows read as names, latest messages and routed models")
    func rowContent() throws {
      let screen = panel(tree)
      defer { screen.close() }
      for line in ["Main", "Explorer", "reading files", "Reader", "Tester", "fast-model"] {
        #expect(showsRowText(line, in: screen))
      }
      #expect(!showsRowText("Sub-agents this session starts appear here.", in: screen))
    }

    @Test("Folding an agent hides what's under it, and unfolding brings it back")
    func folding() async throws {
      let screen = panel(tree)
      defer { screen.close() }
      let table = try #require(screen.allViews.compactMap { $0 as? AgentTreeTableView }.first)
      let outgoing = table.numberOfRows - 1
      try screen.click(button("agents.fold-child", in: screen))
      await screen.settleTasks()
      #expect(table.numberOfRows == outgoing)
      #expect(table.delegate?.tableView?(table, heightOfRow: outgoing) == table.rowHeight)
      #expect(table.delegate?.tableView?(table, shouldSelectRow: outgoing) == false)
      #expect(table.delegate?.tableView?(table, viewFor: nil, row: outgoing) == nil)
      #expect(!showsRowText("Reader", in: screen))
      #expect(showsRowText("Tester", in: screen))
      try screen.click(button("agents.fold-child", in: screen))
      await screen.settleTasks()
      #expect(showsRowText("Reader", in: screen))
    }

    @Test("Live agent updates reuse the visible control and preserve folder choices and navigation")
    func updatesVisibleAgent() throws {
      let log = Log()
      let screen = panel(tree, log: log)
      defer { screen.close() }
      let explorer = try button("agents.child-child", in: screen)
      try screen.click(button("agents.fold-child", in: screen))
      var updated = tree
      updated.currentID = "child"
      updated.nodes[1].harness = "codex-native"
      updated.nodes[1].activity = .done
      updated.nodes[1].statusLabel = "Done"
      updated.nodes[1].preview = "Review complete"
      updated.nodes[1].routedModel = "review-model"
      updated.nodes[1].costLabel = "~$0.02"
      let view = try #require(screen.host.subviews.first)
      AgentTreePanel(state: updated, actions: AgentTreeActions(open: { log.opened.append($0) }))
        .update(view, in: .init())
      screen.settle()
      #expect(try button("agents.child-child", in: screen) === explorer)
      #expect(explorer.isAccessibilitySelected())
      #expect(explorer.accessibilityLabel() == "Explorer, Codex, Done")
      #expect((explorer.accessibilityValue() as? String)?.contains("Estimated cost ~$0.02") == true)
      for text in ["Review complete", "review-model", "~$0.02"] {
        #expect(showsRowText(text, in: screen))
      }
      #expect(!showsRowText("Reader", in: screen))
      try screen.click(explorer)
      try screen.click(button("agents.child-settled", in: screen))
      #expect(log.opened == ["settled"])
    }

    @Test("Refresh reads the tree again, and only shows when the app can")
    func refresh() throws {
      let log = Log()
      let screen = panel(tree, log: log)
      defer { screen.close() }
      try screen.clickControl(at: 0)
      #expect(log.refreshes == 1)

      let without = panel(tree, canRefresh: false)
      defer { without.close() }
      #expect(without.controlFrames.count == screen.controlFrames.count - 1)
    }

    @Test("Agents can't be chosen when the app can't open them, but can still be folded")
    func cannotOpen() throws {
      let screen = panel(tree, canOpen: false, canRefresh: false)
      defer { screen.close() }
      #expect(try !button("agents.child-child", in: screen).isEnabled)
      let fold = try button("agents.fold-child", in: screen)
      #expect(fold.isEnabled)
      try screen.click(fold)
      #expect(!showsRowText("Reader", in: screen))
    }

    @Test("Before the first read there's a spinner, and a failed read says why")
    func emptyTree() throws {
      let loading = panel(AgentTreeState(nodes: [], currentID: "s", isLoading: true))
      defer { loading.close() }
      #expect(try !loading.shows("Couldn't load"))
      #expect(loading.allViews.contains { $0 is NSProgressIndicator })

      let failed = panel(AgentTreeState(nodes: [], currentID: "s", errorMessage: "boom"))
      defer { failed.close() }
      #expect(try failed.shows("Couldn't load the agents: boom"))
      #expect(!failed.allViews.contains { $0 is NSProgressIndicator })
    }

    @Test("A failed refresh keeps the list and says so above it")
    func failedRefresh() throws {
      var state = tree
      state.errorMessage = "boom"
      let screen = panel(state)
      defer { screen.close() }
      #expect(showsRowText("Couldn't refresh: boom", in: screen))
      #expect(showsRowText("Explorer", in: screen))
    }

    @Test("A session with no sub-agents says where they'd appear")
    func onlyRoot() throws {
      let screen = panel(AgentTreeState(nodes: [tree.nodes[0]], currentID: "root"))
      defer { screen.close() }
      #expect(showsRowText("Sub-agents this session starts appear here.", in: screen))
    }

    @Test("The main agent spins while it works")
    func rootSpinner() throws {
      var idle = tree.nodes[0]
      idle.activity = .idle
      let working = panel(AgentTreeState(nodes: [tree.nodes[0]], currentID: "root"))
      defer { working.close() }
      #expect(working.allViews.contains { $0 is NSProgressIndicator })
      let resting = panel(AgentTreeState(nodes: [idle], currentID: "root"))
      defer { resting.close() }
      #expect(!resting.allViews.contains { $0 is NSProgressIndicator })
    }

    @Test("Node help names the reason behind a failure, and each role has its own symbol")
    func nodeFacts() {
      #expect(tree.nodes[3].statusHelp == "Failed: tunnel closed")
      #expect(tree.nodes[1].statusHelp == "Working")
      let symbols = Set(AgentTreeRole.allCases.map(\.systemImage))
      #expect(symbols.count == AgentTreeRole.allCases.count)
    }
  }

  @Suite("Inspector: the agents graph", .serialized)
  @MainActor
  struct InspectorAgentGraphTests {
    private let tree = AgentTreeState(
      nodes: [
        AgentTreeNode(
          id: "root", name: "Main", activity: .working, statusLabel: "Working", childCount: 1),
        AgentTreeNode(
          id: "child", parentID: "root", depth: 1, name: "Explorer", activity: .working,
          statusLabel: "Working", preview: "reading files"),
        AgentTreeNode(
          id: "done", parentID: "root", depth: 1, name: "Finished", activity: .done,
          statusLabel: "Done", isSettled: true),
      ],
      currentID: "root")

    private final class Opened { var ids: [String] = [] }

    private func panelOnGraph(_ opened: Opened? = nil) throws -> OffscreenWindow<NSView> {
      var actions = AgentTreeActions()
      if let opened { actions.open = { opened.ids.append($0) } }
      let screen = OffscreenWindow(
        AgentTreePanel(state: tree, actions: actions).makeView(), width: 700, height: 500)
      let picker = try #require(screen.controlFrames.first)
      try screen.click(CGPoint(x: picker.maxX - 6, y: picker.midY))
      return screen
    }

    private func card(_ id: String, in screen: OffscreenWindow<NSView>) throws -> AgentGraphButton {
      try #require(
        screen.allViews.compactMap { $0 as? AgentGraphButton }.first {
          $0.accessibilityIdentifier() == "agent-graph.\(id)"
        })
    }

    /// The three zoom buttons are at the end of the toolbar.
    private func zoomButton(_ screen: OffscreenWindow<NSView>, fromLast offset: Int) throws {
      try screen.clickControl(at: screen.controlFrames.count - 1 - offset)
    }

    @Test("The picker swaps the list for cards, and back")
    func swapsViews() throws {
      let screen = try panelOnGraph()
      defer { screen.close() }
      #expect(screen.list == nil)
      let explorer = try card("child", in: screen)
      #expect(explorer.accessibilityLabel() == "Explorer, Working")
      #expect((explorer.accessibilityValue() as? String)?.contains("reading files") == true)
      #expect(try card("done", in: screen).node?.isSettled == true)
      let picker = try #require(screen.controlFrames.first)
      try screen.click(CGPoint(x: picker.minX + 6, y: picker.midY))
      #expect(screen.list != nil)
    }

    @Test("A card opens its agent's chat, except the one on screen")
    func cardsOpen() throws {
      let opened = Opened()
      let screen = try panelOnGraph(opened)
      defer { screen.close() }
      try screen.click(card("child", in: screen))
      try screen.click(card("done", in: screen))
      #expect(opened.ids.count == 2)
      #expect(Set(opened.ids) == ["child", "done"])
      let root = try card("root", in: screen)
      #expect(root.isAccessibilitySelected())
      try screen.click(root)
      #expect(opened.ids.count == 2)
    }

    @Test("Zoom grows and shrinks the cards within limits, and Actual Size restores them")
    func zoom() throws {
      let screen = try panelOnGraph()
      defer { screen.close() }
      let document = try #require(screen.allViews.lazy.compactMap { $0 as? NSScrollView }.first)
      let width = { document.documentView?.frame.width ?? 0 }
      let actualSize = width()
      try zoomButton(screen, fromLast: 2)
      let bigger = width()
      #expect(bigger > actualSize)
      for _ in 0..<6 { try zoomButton(screen, fromLast: 2) }
      #expect(width() <= actualSize * 2)
      try zoomButton(screen, fromLast: 0)
      #expect(width() == actualSize)
      for _ in 0..<8 { try zoomButton(screen, fromLast: 1) }
      let smallest = width()
      #expect(smallest < actualSize)
      #expect(smallest >= actualSize * 0.4)
    }

    @Test("Without a way to open agents, cards can't be chosen")
    func cardsDisabled() throws {
      let screen = try panelOnGraph()
      defer { screen.close() }
      for node in tree.nodes { #expect(try !card(node.id, in: screen).isEnabled) }
    }

    @Test("A distant card keeps its keyboard focus and opens its current agent after an update")
    func refreshesFocusedCard() throws {
      var state = tree
      for index in 0..<24 {
        state.nodes.append(
          .init(
            id: "agent-\(index)", parentID: "root", depth: 1,
            name: "Worker \(index)", activity: .working, statusLabel: "Working"))
      }
      let opened = Opened()
      func graph() -> AgentTreeGraph {
        AgentTreeGraph(state: state, open: { opened.ids.append($0) })
      }
      let view = graph().makeView()
      let screen = OffscreenWindow(view, width: 380, height: 280)
      defer { screen.close() }
      let last = try card("agent-23", in: screen)
      let scroll = try #require(last.enclosingScrollView)
      #expect(!last.frame.intersects(scroll.documentVisibleRect))
      #expect(screen.window.makeFirstResponder(last))
      screen.settle()
      #expect(last.frame.intersects(scroll.documentVisibleRect))
      let prior = scroll.contentView.bounds.origin
      state.nodes[state.nodes.count - 1].activity = .failed
      state.nodes[state.nodes.count - 1].statusLabel = "Failed"
      state.nodes[state.nodes.count - 1].statusDetail = "Build failed"
      graph().update(view, in: .init())
      screen.settle()
      #expect(try card("agent-23", in: screen) === last)
      #expect(screen.window.firstResponder === last)
      #expect(last.accessibilityLabel() == "Worker 23, Failed")
      #expect(last.toolTip?.contains("Build failed") == true)
      #expect(prior == scroll.contentView.bounds.origin)
      try screen.press(keyCode: 49, characters: " ")
      #expect(opened.ids == ["agent-23"])
      #expect(screen.allViews.compactMap { $0 as? NSProgressIndicator }.count < 10)
    }

    @Test("Each state draws its own tile and card")
    func tilesAndCards() throws {
      let activities: [AgentTreeActivity] = [
        .needsYou, .failed, .disconnected, .done, .idle, .other,
      ]
      let tiles = try activities.map {
        try RenderSupport.picture(AgentStatusTile(activity: $0).makeView(), width: 40, height: 40)
      }
      #expect(Set(tiles).count == activities.count)
      let spinner = try RenderSupport.picture(
        AgentStatusTile(activity: .working).makeView(), width: 40, height: 40)
      #expect(!tiles.contains(spinner))
      _ = try RenderSupport.picture(
        AgentStatusTile(activity: .launching).makeView(), width: 40, height: 40)

      let cards = try AgentTreeActivity.allCases.map { activity in
        let state = AgentTreeState(
          nodes: [
            AgentTreeNode(id: "root", name: "Main"),
            AgentTreeNode(id: "c", parentID: "root", depth: 1, name: "C", activity: activity),
          ],
          currentID: "root")
        return try RenderSupport.picture(
          AgentTreeGraph(state: state, open: nil).makeView(), width: 300, height: 300)
      }
      #expect(Set(cards).count > 4)
    }
  }
#endif
