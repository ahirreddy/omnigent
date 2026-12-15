#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  /// What the dock leaves to the transcript, and who answers Command-Return.
  @Suite("Decision dock: inline cards and the shortcut", .serialized)
  @MainActor
  struct DecisionDockSurfaceTests {
    private let log = DecisionDockLog()

    private func open(
      _ state: ConversationViewState, startsExpanded: Bool = false,
      surfaces: DecisionSurfaces? = nil, owner: CommandReturnOwner? = nil
    ) -> (OffscreenWindow<NSView>, DecisionDockModelHost) {
      openDock(
        state, log: log, startsExpanded: startsExpanded, surfaces: surfaces, owner: owner)
    }

    private func request(_ id: String) -> DecisionCard {
      .sample(id: id, detail: "Do \(id)")
    }

    @Test("An expanded selector keeps its focused request as it moves and its response changes")
    func selectorKeepsFocus() throws {
      let cards = [request("one"), request("two"), request("three")]
      let (screen, host) = open(.requests(cards), startsExpanded: true)
      defer { screen.close() }
      let button = try #require(
        screen.allViews.compactMap { $0 as? MacApprovalSummaryButton }
          .first { $0.accessibilityIdentifier() == "dock-decision-select-two" })
      #expect(screen.window.makeFirstResponder(button))
      try screen.clickElement("dock-decision-select-two")
      #expect(button.isAccessibilitySelected())
      host.state = .requests([cards[2], cards[1], cards[0]], phases: ["two": .resolving])
      screen.settle()
      #expect(screen.window.firstResponder === button)
      #expect(
        screen.allViews.compactMap { $0 as? NSProgressIndicator }
          .contains { $0.accessibilityLabel() == "Sending your response" })
      host.state = .requests(
        [cards[2], .sample(id: "two", detail: "Do two", answered: true), cards[0]],
        phases: ["two": .answered(summary: "Approved")])
      screen.settle()
      #expect(screen.window.firstResponder === button)
      #expect(button.isAccessibilitySelected())
      #expect(try screen.shows("Approved"))
      host.state = .requests([cards[2], cards[0]])
      screen.settle()
      #expect(
        screen.allViews.compactMap { $0 as? MacApprovalSummaryButton }
          .first { $0.accessibilityIdentifier() == "dock-decision-select-three" }?
          .isAccessibilitySelected() == true)
      #expect(log.responses.isEmpty)
    }

    @Test("Scroll to a mirrored request and open its child without answering or changing selection")
    func scrollToRequester() throws {
      var opened: [String] = []
      var actions = log.actions
      actions.openChild = { opened.append($0) }
      let child = DecisionCard.sample(id: "mirror", targetSessionId: "child")
      let cards = (1...12).map { request(String($0)) } + [child]
      let host = DecisionDockModelHost(.requests(cards, readOnly: true))
      let screen = OffscreenWindow(
        DecisionDockScreen(host: host, actions: actions, startsExpanded: true).makeView())
      defer { screen.close() }
      screen.settle()
      let requester = try #require(
        screen.allViews.compactMap { $0 as? NSButton }
          .first { $0.accessibilityIdentifier() == "dock-decision-requester-mirror" })
      let scroll = try #require(requester.enclosingScrollView)
      let document = try #require(scroll.documentView)
      #expect(scroll.bounds.height <= 156)
      #expect(document.bounds.height > scroll.bounds.height)
      #expect(requester.bounds.width > 0)
      requester.scrollToVisible(requester.bounds)
      screen.settle()
      #expect(
        scroll.documentVisibleRect.contains(requester.convert(requester.bounds, to: document)))
      try screen.clickElement("dock-decision-requester-mirror")
      #expect(opened == ["child"])
      #expect(
        screen.allViews.compactMap { $0 as? MacApprovalSummaryButton }
          .first { $0.accessibilityIdentifier() == "dock-decision-select-1" }?
          .isAccessibilitySelected() == true)
      #expect(log.responses.isEmpty)
    }

    // MARK: Inline cards

    private func onScreen(_ ids: String...) -> DecisionSurfaces {
      let surfaces = DecisionSurfaces()
      for id in ids {
        surfaces.report(id, isOnScreen: true, showsApprove: true)
      }
      surfaces.layoutEnded()
      return surfaces
    }

    @Test("A request on screen inline is only named by the dock")
    func summaryOne() throws {
      let (screen, _) = open(.requests([request("one")]), surfaces: onScreen("one"))
      defer { screen.close() }
      #expect(try screen.shows("1 request needs you \u{00B7} Answer it above"))
      #expect(screen.buttons.isEmpty)
    }

    @Test("Several on screen inline are named together")
    func summaryMany() throws {
      let (screen, _) = open(
        .requests([request("one"), request("two")]), surfaces: onScreen("one", "two"))
      defer { screen.close() }
      #expect(try screen.shows("2 requests need you \u{00B7} Answer them above"))
    }

    @Test("With one inline and one not, the dock lists the other and counts the first as above")
    func partlyInline() throws {
      let (screen, _) = open(
        .requests([request("one"), request("two")]), surfaces: onScreen("one"))
      defer { screen.close() }
      #expect(try screen.shows("2 requests need you \u{00B7} 1 above"))
      #expect(try screen.shows("Do two"))
      #expect(try !screen.shows("Do one"))
      #expect(screen.buttons.count == 4)
      try screen.tapButton(0)
      #expect(try screen.shows("2 requests need you \u{00B7} 1 above"))
      #expect(try screen.shows("Collapse"))
    }

    @Test("A card scrolled into view reports itself, and the dock leaves it to the transcript")
    func reporterDrivesDock() async throws {
      let surfaces = DecisionSurfaces()
      let file = DecisionFileChange(path: "Sources/Reviewed.swift", added: 2, kind: .modify)
      let card = DecisionCard.sample(id: "one", permissions: PermissionOptions(files: [file]))
      let state = ConversationViewState.requests([card])
      var values = NativeViewContext()
      values.conversationActions = log.actions
      values.decisionSurfaces = surfaces
      let footer = TranscriptTableFooterView(footer: TranscriptTableFooter(decisions: state))
      let root = NativeStack()
      root.append(NativeScrollPane(content: footer.makeView(in: values)), share: 1)
      root.append(DecisionDock(state: state, actions: log.actions).makeView(in: values))
      let screen = OffscreenWindow(root)
      defer { screen.close() }
      await screen.settleTasks()
      #expect(surfaces.visibility.onScreen == ["one"])
      #expect(surfaces.visibility.approvable == ["one"])
      #expect(try screen.shows("Answer it above"))
      #expect(try screen.shownText().filter { $0 == "Reviewed.swift" }.count == 1)
      try screen.tapButton(0)
      #expect(log.responses == ["one:Approved"])
    }

    @Test("Without a tracker a card just draws, and leaving the screen clears its report")
    func reporterEdges() async throws {
      let bare = OffscreenWindow(
        InlineDecisionReporter(
          contentLabel("Bare", font: .systemFont(ofSize: 14)), id: "one", showsApprove: true,
          in: .init()))
      defer { bare.close() }
      bare.settle()
      #expect(try bare.shows("Bare"))

      let surfaces = DecisionSurfaces()
      let toggle = DecisionDockModelHost(.requests([request("one")]))
      let values = NativeViewContext().setting(\.decisionSurfaces, surfaces)
      let card = ObservedContent(
        reading: { toggle.state.decisions.isEmpty },
        render: { empty in
          if empty { return nil }
          return InlineDecisionReporter(
            SizedContent(NSView(), height: 200), id: "one", showsApprove: false, in: values)
        })
      let root = NativeScrollPane(content: card)
      let screen = OffscreenWindow(root)
      defer { screen.close() }
      screen.settle()
      #expect(surfaces.visibility.onScreen == ["one"])
      toggle.state = .requests([])
      await screen.settleTasks()
      #expect(surfaces.visibility.onScreen.isEmpty)
    }

    // MARK: Command-Return

    private func pressCommandReturn(_ screen: OffscreenWindow<NSView>) throws {
      _ = try screen.pressShortcut(
        keyCode: ComposerKey.returnKey, characters: "\r", modifiers: .command)
    }

    @Test("Command-Return approves the first row that can answer")
    func shortcutRow() throws {
      let (screen, _) = open(.requests([.command("a\nb", id: "long"), request("short")]))
      defer { screen.close() }
      try pressCommandReturn(screen)
      #expect(log.responses == ["short:Approved"])
    }

    @Test("Command-Return approves the selected request when expanded")
    func shortcutExpanded() throws {
      let (screen, _) = open(.requests([request("one"), request("two")]), startsExpanded: true)
      defer { screen.close() }
      try screen.tapButton(2)
      try pressCommandReturn(screen)
      #expect(log.responses == ["two:Approved"])
    }

    @Test("Command-Return is the draft's when the draft owns it")
    func shortcutOwnedBySend() throws {
      let (screen, _) = open(.requests([request("one")]), owner: .send)
      defer { screen.close() }
      try pressCommandReturn(screen)
      #expect(log.responses.isEmpty)
    }
  }
#endif
