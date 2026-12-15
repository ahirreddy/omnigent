#if os(macOS)
  import AppKit
  import Vision
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  /// What the share and fork sheets ask for.
  @MainActor
  final class SheetLog {
    var calls: [String] = []
    var choices: ForkChoices?
  }

  @MainActor func inspectorShareSheet(
    _ state: ShareViewState, _ actions: ShareActions, log: SheetLog
  ) -> OffscreenWindow<NSView> {
    let root = ComposerSheetHost(size: CGSize(width: 520, height: 520)) { context in
      ShareSheet(state: state, actions: actions) {
        log.calls.append("done")
      }.makeView(in: context)
    }
    return OffscreenWindow(root, width: 700, height: 700)
  }

  @Suite("Inspector: the share sheet", .serialized)
  @MainActor
  struct InspectorShareSheetTests {
    private let ada = ShareGrant(id: "ada", principal: "ada@example.com", role: .read)

    private func actions(_ log: SheetLog) -> ShareActions {
      ShareActions(
        setGeneralAccess: { log.calls.append("access \($0)") },
        setWorkspaceFiles: { log.calls.append("files \($0)") },
        addGrant: { log.calls.append("add \($0) \($1.rawValue)") },
        setRole: { log.calls.append("role \($0.id) \($1.rawValue)") },
        removeGrant: { log.calls.append("remove \($0.id)") })
    }

    private func sheet(_ state: ShareViewState, _ actions: ShareActions, log: SheetLog)
      -> OffscreenWindow<NSView>
    {
      SystemSideEffects.reset()
      return inspectorShareSheet(state, actions, log: log)
    }

    @Test("With no grants it says so; Done closes")
    func empty() throws {
      let log = SheetLog()
      let screen = sheet(ShareViewState(), actions(log), log: log)
      defer { screen.close() }
      #expect(try screen.shows("Share this session"))
      #expect(try screen.shows("No grants yet."))
      try screen.clickElement("share-done")
      #expect(log.calls == ["done"])
    }

    @Test("General access is a picker of its options")
    func generalAccess() throws {
      let log = SheetLog()
      let screen = sheet(ShareViewState(), actions(log), log: log)
      defer { screen.close() }
      let picker = try #require(screen.pickers.first)
      try screen.pick("Anyone in the workspace can view", in: picker)
      #expect(log.calls == ["access Anyone in the workspace can view"])
    }

    @Test("Without the action general access can't change")
    func generalAccessDisabled() throws {
      let log = SheetLog()
      let screen = sheet(ShareViewState(), ShareActions(), log: log)
      defer { screen.close() }
      #expect(try #require(screen.pickers.first).isEnabled == false)
    }

    @Test("Workspace files is a switch, shown only when the server can store it")
    func workspaceFiles() throws {
      let log = SheetLog()
      let screen = sheet(ShareViewState(), actions(log), log: log)
      defer { screen.close() }
      #expect(try screen.shows("Workspace files"))
      let toggle = try screen.tabButton("share-workspace-files")
      #expect(toggle.state == .off)
      toggle.performClick(nil)
      #expect(log.calls == ["files true"])
      let without = sheet(ShareViewState(), ShareActions(), log: log)
      defer { without.close() }
      #expect(try !without.shows("Workspace files"))
    }

    @Test("A grant's role changes, and it can be removed")
    func grant() throws {
      let log = SheetLog()
      let screen = sheet(ShareViewState(grants: [ada]), actions(log), log: log)
      defer { screen.close() }
      #expect(try screen.shows("ada@example.com"))
      #expect(try !screen.shows("No grants yet."))
      try screen.pick("Edit", in: screen.tabButton("share-role-ada"))
      #expect(log.calls == ["role ada edit"])
      try screen.clickElement("share-remove-ada")
      #expect(log.calls == ["role ada edit", "remove ada"])
    }

    @Test("Without the action a grant can't be removed")
    func noRemove() throws {
      let log = SheetLog()
      var limited = actions(log)
      limited.removeGrant = nil
      let screen = sheet(ShareViewState(grants: [ada]), limited, log: log)
      defer { screen.close() }
      #expect(!screen.allViews.contains { $0.accessibilityIdentifier() == "share-remove-ada" })
    }

    private func field(_ screen: OffscreenWindow<NSView>) throws -> NSTextField {
      try #require(screen.allViews.compactMap { $0 as? NSTextField }.first { $0.isEditable })
    }

    @Test("Add invites the typed person with the chosen role, then clears the field")
    func add() async throws {
      let log = SheetLog()
      let screen = sheet(ShareViewState(), actions(log), log: log)
      defer { screen.close() }
      #expect(try !screen.tabButton("share-add").isEnabled)
      let input = try field(screen)
      try screen.click(input)
      try screen.type("  bob@example.com ")
      await screen.settleTasks()
      #expect(try screen.tabButton("share-add").isEnabled)
      try screen.pick("Edit", in: screen.tabButton("share-add-role"))
      try screen.clickElement("share-add")
      await screen.settleTasks()
      #expect(log.calls == ["add bob@example.com edit"])
      #expect(input.stringValue.isEmpty)
      #expect(try !screen.tabButton("share-add").isEnabled)
    }

    @Test("Return in the field adds too, but blank text adds nothing")
    func addWithReturn() throws {
      let log = SheetLog()
      let screen = sheet(ShareViewState(), actions(log), log: log)
      defer { screen.close() }
      try screen.click(try field(screen))
      try screen.type("   ")
      try screen.press(keyCode: 36, characters: "\r")
      #expect(log.calls.isEmpty)
      try screen.type("bob")
      try screen.press(keyCode: 36, characters: "\r")
      #expect(log.calls == ["add bob read"])
    }

    @Test("Without the action nothing can be added")
    func cantAdd() throws {
      let log = SheetLog()
      let screen = sheet(ShareViewState(), ShareActions(), log: log)
      defer { screen.close() }
      #expect(try field(screen).isEnabled == false)
    }

    @Test("An error shows")
    func error() throws {
      let log = SheetLog()
      let screen = sheet(ShareViewState(errorMessage: "Couldn't save"), actions(log), log: log)
      defer { screen.close() }
      #expect(try screen.shows("Couldn't save"))
    }

    @Test("Opening a session QR discloses its scan target without changing permissions")
    func mobileCode() throws {
      let log = SheetLog()
      var state = ShareViewState()
      let session = try #require(URL(string: "omnigent://example.com:8443/c/conv_a"))
      state.mobileLink = session
      var grants = actions(log)
      grants.setWorkspaceFiles = nil
      let screen = sheet(state, grants, log: log)
      defer { screen.close() }
      let sharing = try #require(screen.window.attachedSheet)
      #expect(sharing.attachedSheet == nil)
      // The form’s focus proxy and General access precede Open in mobile app.
      try screen.clickElement("share-mobile")
      let mobile = try #require(sharing.attachedSheet?.contentView)
      #expect(try screen.shownText(under: mobile).contains("Existing session permissions apply."))
      #expect(try scannedQR(in: mobile) == session.absoluteString)
      #expect(log.calls.isEmpty)
    }

    @Test("A file QR appears only after workspace sharing is confirmed", arguments: [false, true])
    func mobileFile(confirmed: Bool) async throws {
      let log = SheetLog()
      var state = ShareViewState()
      let session = try #require(URL(string: "omnigent://example.com/c/conv_a"))
      let file = try #require(
        URL(string: "omnigent://example.com/c/conv_a?file=work%2Bnotes.md&fullscreen=1"))
      state.mobileLink = session
      var actions = actions(log)
      actions.mobileFile = { ("work+notes.md", file) }
      actions.prepareMobileFile = {
        log.calls.append("prepare")
        return confirmed
      }
      let screen = OffscreenWindow(ShareSheet(state: state, actions: actions) {}.makeView())
      defer { screen.close() }
      #expect(try screen.shows("turns on workspace browsing"))
      try screen.clickElement("share-mobile-file")
      await screen.settleTasks()
      #expect(log.calls == ["prepare"])
      if confirmed {
        let sheet = try #require(screen.window.attachedSheet?.contentView)
        #expect(try scannedQR(in: sheet) == file.absoluteString)
      } else {
        #expect(screen.window.attachedSheet == nil)
        #expect(try screen.shows("Workspace file access could not be confirmed"))
      }
    }

    private func scannedQR(in view: NSView) throws -> String? {
      let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
      view.cacheDisplay(in: view.bounds, to: bitmap)
      let image = try #require(bitmap.cgImage)
      let scan = VNDetectBarcodesRequest()
      scan.symbologies = [.qr]
      try VNImageRequestHandler(cgImage: image).perform([scan])
      return scan.results?.first?.payloadStringValue
    }

    @Test("Copy link copies the session's link and says so")
    func copyLink() async throws {
      let log = SheetLog()
      let link = try #require(URL(string: "https://example.test/s"))
      let screen = sheet(ShareViewState(link: link), actions(log), log: log)
      defer { screen.close() }
      #expect(try screen.shows("Copy link"))
      #expect(try screen.shows("Share\u{2026}"))
      // Copy link, Share, Done.
      try screen.clickElement("share-copy-link")
      await screen.settleTasks()
      #expect(SystemSideEffects.pasteboard.string(forType: .string) == "https://example.test/s")
      #expect(try screen.shows("Copied!"))
    }
  }
#endif
