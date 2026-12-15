#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  /// Browse Folders in the Switch Host sheet: a sheet over the sheet, whose choice fills the field.
  @Suite("Composer: choosing a folder for a host move", .serialized)
  @MainActor
  struct ComposerGapsHostMoveTests {
    private final class Log {
      var choices: [HostMoveChoice] = []
      var closes = 0
      /// Holds a move in flight until a test lets it finish.
      var pendingMove: CheckedContinuation<HostMoveOutcome, Never>?
    }
    private let log = Log()

    private func actions() -> HostMoveActions {
      let log = log
      return HostMoveActions(
        loadHosts: {
          .success([
            HostMoveTarget(id: "old", name: "Old Mac", isOnline: true),
            HostMoveTarget(id: "new", name: "New Mac", isOnline: true),
          ])
        },
        home: { _ in "/Users/me" },
        browse: { _, _ in
          .success(FolderListing(path: "/srv/project", parent: "/srv", folders: []))
        },
        submit: {
          log.choices.append($0)
          return .moved
        })
    }

    // The spinner moves Cancel under the pointer, so a double click on Switch Host lands on it.
    @Test("A second click while a move is in flight neither moves it twice nor closes the sheet")
    func moveInFlight() async throws {
      let log = log
      var actions = actions()
      actions.submit = { choice in
        log.choices.append(choice)
        return await withCheckedContinuation { log.pendingMove = $0 }
      }
      let screen = OffscreenWindow(
        ComposerSheetHost { context in
          HostMoveSheet(kind: .switchHost(currentHostID: "old"), actions: actions) {
            log.closes += 1
          }.makeView(in: context)
        })
      defer { screen.close() }
      _ = MainLoop.settle(until: { screen.window.attachedSheet != nil })
      await screen.drainTasks()
      let confirm = try #require(screen.buttons.last)
      try screen.click(screen.clickPoint(confirm))
      #expect(try await screen.eventually { log.pendingMove != nil })
      try screen.click(screen.clickPoint(confirm))
      await screen.drainTasks()
      #expect(log.choices.count == 1)
      #expect(log.closes == 0)
      log.pendingMove?.resume(returning: .moved)
      #expect(try await screen.eventually { log.closes == 1 })
    }

    @Test("The folder chosen in Browse is where the session moves")
    func choosesFolder() async throws {
      let screen = OffscreenWindow(
        ComposerSheetHost { context in
          HostMoveSheet(kind: .switchHost(currentHostID: "old"), actions: actions()) {}.makeView(
            in: context)
        })
      defer { screen.close() }
      _ = MainLoop.settle(until: { screen.window.attachedSheet != nil })
      await screen.drainTasks()
      // The icon-only Browse button sits before Cancel and Switch Host.
      try screen.tapButton(fromEnd: 2)
      let isBrowserUp = try await screen.eventually { screen.activeWindow.attachedSheet != nil }
      #expect(isBrowserUp)
      await screen.drainTasks()
      // A sheet over the sheet is out of the window helper's reach; Return is its Choose.
      let browser = try #require(screen.activeWindow.attachedSheet)
      let returnKey = try #require(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
          windowNumber: browser.windowNumber, context: nil, characters: "\r",
          charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: ComposerKey.returnKey))
      #expect(browser.performKeyEquivalent(with: returnKey))
      #expect(try await screen.eventually { screen.activeWindow.attachedSheet == nil })
      try screen.tapButton(fromEnd: 0)
      await screen.drainTasks()
      #expect(log.choices == [HostMoveChoice(hostID: "new", workspace: "/srv/project")])
    }
  }

  extension ComposerGapsHostMoveTests {
    @Test("Cancel in Browse goes back to the move sheet with its directory as it was")
    func cancelsBrowse() async throws {
      let screen = OffscreenWindow(
        ComposerSheetHost { context in
          HostMoveSheet(kind: .switchHost(currentHostID: "old"), actions: actions()) {}.makeView(
            in: context)
        })
      defer { screen.close() }
      _ = MainLoop.settle(until: { screen.window.attachedSheet != nil })
      await screen.drainTasks()
      // The icon-only Browse button sits before Cancel and Switch Host.
      try screen.tapButton(fromEnd: 2)
      #expect(try await screen.eventually { screen.activeWindow.attachedSheet != nil })
      await screen.drainTasks()
      // A sheet over the sheet is out of the window helper's reach; Esc is its Cancel.
      let browser = try #require(screen.activeWindow.attachedSheet)
      let escape = try #require(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
          windowNumber: browser.windowNumber, context: nil, characters: "\u{1B}",
          charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: ComposerKey.escape))
      #expect(browser.performKeyEquivalent(with: escape))
      #expect(try await screen.eventually { screen.activeWindow.attachedSheet == nil })
      #expect(screen.window.attachedSheet != nil, "the move sheet is still up")
      try screen.tapButton(fromEnd: 0)
      await screen.drainTasks()
      #expect(log.choices == [HostMoveChoice(hostID: "new", workspace: "/Users/me")])
    }
  }
#endif
