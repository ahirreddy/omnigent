#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  /// The phone's presentation of the dock: a sheet listing each request, each opening in full.
  @Suite("Decision dock: the phone's sheet", .serialized)
  @MainActor
  struct DecisionSheetTests {
    private let log = DecisionDockLog()

    private func request(_ id: String, answered: Bool = false) -> DecisionCard {
      .sample(id: id, detail: "Do \(id)", answered: answered)
    }

    private func phone(
      _ state: ConversationViewState
    ) -> (OffscreenWindow<NSView>, DecisionDockModelHost) {
      let host = DecisionDockModelHost(state)
      let screen = OffscreenWindow(
        DecisionDockScreen(host: host, actions: log.actions, layoutWidth: .compact).makeView())
      screen.settle()
      return (screen, host)
    }

    @Test("A phone shows one row and the count; Show all opens the list in a sheet")
    func showAll() throws {
      let (screen, _) = phone(.requests([request("one"), request("two")]))
      defer { screen.close() }
      #expect(try screen.shows("2 requests need you"))
      #expect(try screen.shows("Do one"))
      #expect(try !screen.shows("Do two"))
      #expect(try !screen.shows("Show 1 more"))
      try screen.tapButton(0)
      #expect(try MainLoop.settle(until: { try screen.shows("Do two") }))
      #expect(screen.window.attachedSheet != nil)
      #expect(screen.activeWindow.frame.height >= 560)
      try screen.clickElement("decision-sheet-done")
      #expect(MainLoop.settle(until: { screen.window.attachedSheet == nil }))
    }

    @Test("A row opens its request straight in the sheet, whose answer goes to the host")
    func openRow() throws {
      let (screen, _) = phone(.requests([.command("a\nb", id: "long")]))
      defer { screen.close() }
      // The row's own button.
      try screen.tapButton(0)
      #expect(try MainLoop.settle(until: { try screen.shows("Command approval") }))
      #expect(screen.window.attachedSheet != nil)
      #expect(screen.activeWindow.frame.height >= 560)
    }

    @Test("When nothing is left waiting the sheet closes")
    func closesWhenEmpty() async throws {
      let (screen, host) = phone(.requests([request("one"), request("two")]))
      defer { screen.close() }
      try screen.tapButton(0)
      #expect(MainLoop.settle(until: { screen.window.attachedSheet != nil }))
      host.state = .requests([request("one", answered: true), request("two", answered: true)])
      await screen.settleTasks()
      #expect(MainLoop.settle(until: { screen.window.attachedSheet == nil }))
    }

    private struct SheetHost {
      let host: DecisionDockModelHost
      let actions: ConversationActions
      let start: [String]

      func makeView() -> NSView {
        ComposerSheetHost(size: CGSize(width: 480, height: 500)) { context in
          let path = NativeValue.local(start)
          let closes = NativeValue.local(0)
          let label = ObservedContent {
            contentLabel("path \(path.value) closes \(closes.value)", font: context.font(.body))
          }
          let sheet = DecisionTestSurface {
            host.state
          } show: { state, root in
            if let current = root.content as? DecisionSheetControl {
              current.refresh(state: state, actions: actions)
            } else {
              root.content = DecisionSheet(
                state: state, actions: actions, path: path, close: { closes.value += 1 }
              ).makeView(in: context)
            }
          }
          let stack = NativeStack(views: [label])
          stack.append(sheet, share: 1)
          return stack
        }
      }
    }

    private func sheet(
      _ state: ConversationViewState, start: [String] = []
    ) -> (OffscreenWindow<NSView>, DecisionDockModelHost) {
      let host = DecisionDockModelHost(state)
      let screen = OffscreenWindow(
        SheetHost(host: host, actions: log.actions, start: start).makeView())
      // The sheet is up once it shows the path its appearance set.
      _ = try? MainLoop.settle(until: { try screen.shows("path \(start) closes 0") })
      return (screen, host)
    }

    @Test("The sheet lists each request with who asks")
    func list() throws {
      var state = ConversationViewState.requests([
        .command("swift test", id: "one"), request("two"),
      ])
      state.header.settings = SessionSettings(harness: "codex")
      let (screen, _) = sheet(state)
      defer { screen.close() }
      #expect(try screen.shows("Requests"))
      #expect(try screen.shows("Run swift test"))
      #expect(try screen.shows("Do two"))
      #expect(try screen.shows("Codex"))
    }

    @Test("An open request shows in full and answers to the host")
    func detail() throws {
      let (screen, _) = sheet(.requests([request("one")]), start: ["one"])
      defer { screen.close() }
      #expect(try screen.shows("Approval required"))
      #expect(try screen.shows("Do one"))
      try screen.clickElement("sheet-approval-approve-one")
      #expect(log.responses == ["one:Approved"])
    }

    @Test("A click on a row of the list opens that request, and Back returns to the list")
    func rowThenBack() async throws {
      let (screen, _) = sheet(.requests([request("one"), request("two")]))
      defer { screen.close() }
      #expect(try screen.shows("path [] closes 0"))
      #expect(try !screen.shows("Approval required"))
      try screen.clickElement("sheet-decision-select-two")
      await screen.settleTasks()
      #expect(try MainLoop.settle(until: { try screen.shows("Approval required") }))
      #expect(try screen.shows("path [\"two\"] closes 0"))
      try screen.clickElement("decision-sheet-back")
      await screen.settleTasks()
      #expect(try MainLoop.settle(until: { try !screen.shows("Approval required") }))
      #expect(try screen.shows("path [] closes 0"))
      #expect(log.responses.isEmpty)
    }

    @Test("A request that's gone says it was answered")
    func gone() throws {
      let (screen, _) = sheet(.requests([request("one")]), start: ["missing"])
      defer { screen.close() }
      #expect(try screen.shows("Request answered"))
      #expect(try screen.shows("This request is no longer waiting for you."))
    }

    @Test("Answering the open request goes back to the list; answering them all closes")
    func returnsToList() async throws {
      let (screen, host) = sheet(.requests([request("one"), request("two")]), start: ["one"])
      defer { screen.close() }
      #expect(try screen.shows("path [\"one\"] closes 0"))
      host.state = .requests([request("one", answered: true), request("two")])
      await screen.settleTasks()
      #expect(try MainLoop.settle(until: { try screen.shows("path [] closes 0") }))
      host.state = .requests([request("one", answered: true), request("two", answered: true)])
      await screen.settleTasks()
      #expect(try MainLoop.settle(until: { try screen.shows("path [] closes 1") }))
    }

    @Test("Another request being answered leaves the open one where it is")
    func staysOpen() async throws {
      let (screen, host) = sheet(.requests([request("one"), request("two")]), start: ["one"])
      defer { screen.close() }
      host.state = .requests([request("one"), request("two", answered: true)])
      await screen.settleTasks()
      #expect(try screen.shows("path [\"one\"] closes 0"))
    }

    @Test("Done closes the sheet")
    func done() async throws {
      let (screen, _) = sheet(.requests([request("one")]))
      defer { screen.close() }
      try screen.clickElement("decision-sheet-done")
      await screen.settleTasks()
      #expect(try screen.shows("closes 1"))
    }
  }
#endif
