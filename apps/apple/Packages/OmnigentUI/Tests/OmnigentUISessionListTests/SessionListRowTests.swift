#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @Suite("Sidebar: one session row", .serialized)
  @MainActor
  struct SessionListRowTests {
    private let session = SessionSummary(id: "s", title: "Fix the build", updatedAt: 0)
    private var spy: SidebarSpy { SidebarSpy(SidebarFixture.state) }
    private let middle = CGPoint(x: 140, y: 16)

    @Test("hovering reveals Pin, Archive and More, which do what they say")
    func hoverButtons() throws {
      let spy = spy
      let screen = OffscreenWindow(
        SessionRowTestHost(spy: spy, session: session).makeView(), width: 280, height: 32)
      defer { screen.close() }
      let cell = try #require(screen.allViews.compactMap { $0 as? MacSidebarSessionCell }.first)
      #expect(cell.face.controls == nil)
      let controls = try screen.hoverSessionControls()
      #expect(controls.subviews.filter { !$0.isHidden }.count == 3)
      controls.pin.performClick(nil)
      controls.archive.performClick(nil)
      #expect(spy.calls == ["pin s true", "archive s true"])
      cell.mouseExited(with: NSEvent())
      #expect(controls.isHidden)
    }

    @Test("the hover More menu opens the row's menu, and its items run")
    func hoverMoreMenu() throws {
      let spy = spy
      let screen = OffscreenWindow(
        SessionRowTestHost(spy: spy, session: session).makeView(), width: 280, height: 32)
      defer { screen.close() }
      let menu = try #require(try screen.hoverSessionControls().actionMenu)
      #expect(menu.titles.prefix(2) == ["Pin", "Share"])
      try screen.choose("Archive", in: menu)
      try screen.choose("Rename\u{2026}", in: menu)
      try screen.choose("Mark as unread", in: menu)
      #expect(spy.calls == ["archive s true", "rename prompt", "unread s true"])
    }

    @Test("the hover Unpin and Unarchive ask for the opposite")
    func hoverOpposites() throws {
      let spy = spy
      var pinned = session
      pinned.isPinned = true
      let screen = OffscreenWindow(
        SessionRowTestHost(spy: spy, session: pinned).makeView(), width: 280, height: 32)
      defer { screen.close() }
      let controls = try screen.hoverSessionControls()
      controls.pin.performClick(nil)
      controls.archive.performClick(nil)
      #expect(spy.calls == ["pin s false", "archive s true"])

      var archived = session
      archived.isArchived = true
      let other = OffscreenWindow(
        SessionRowTestHost(spy: spy, session: archived).makeView(), width: 280, height: 32)
      defer { other.close() }
      let archivedControls = try other.hoverSessionControls()
      #expect(archivedControls.pin.isHidden && !archivedControls.archive.isHidden)
      spy.calls = []
      archivedControls.archive.performClick(nil)
      #expect(spy.calls == ["archive s false"])
    }

    @Test("a hover Pin at the limit does nothing rather than exceed it")
    func hoverPinAtLimit() throws {
      let spy = spy
      let screen = OffscreenWindow(
        SessionRowTestHost(spy: spy, session: session, pinLimitReached: true).makeView(),
        width: 280,
        height: 32)
      defer { screen.close() }
      let pin = try screen.hoverSessionControls().pin
      #expect(!pin.isEnabled)
      pin.performClick(nil)
      #expect(spy.calls.isEmpty)
    }

    @Test("a row with nothing to hover for, or being selected, shows no buttons")
    func noHoverButtons() throws {
      let spy = spy
      let locked = SessionSummary(id: "s", title: "T", canPin: false, canArchive: false)
      let screen = OffscreenWindow(
        SessionRowTestHost(spy: spy, session: locked).makeView(), width: 280, height: 32)
      defer { screen.close() }
      let screenCell = try #require(
        screen.allViews.compactMap { $0 as? MacSidebarSessionCell }.first)
      screenCell.mouseEntered(with: NSEvent())
      #expect(screenCell.face.controls == nil)

      let selecting = OffscreenWindow(
        SessionRowTestHost(spy: spy, session: session, isSelecting: true, isChecked: true)
          .makeView(),
        width: 280,
        height: 32)
      defer { selecting.close() }
      let selectingCell = try #require(
        selecting.allViews.compactMap { $0 as? MacSidebarSessionCell }.first)
      selectingCell.mouseEntered(with: NSEvent())
      #expect(selectingCell.face.controls == nil)
    }

    @Test("the context menu of a row outside a list runs the prompts it was given")
    func prompts() throws {
      let spy = spy
      var stoppable = session
      stoppable.canStop = true
      let screen = OffscreenWindow(
        SessionRowTestHost(spy: spy, session: stoppable).makeView(), width: 280, height: 32)
      defer { screen.close() }
      let menu = try #require(try screen.contextMenu(at: middle))
      try screen.choose("Rename\u{2026}", in: menu)
      try screen.choose("Delete\u{2026}", in: menu)
      try screen.choose("Stop session", in: menu)
      #expect(spy.calls == ["rename prompt", "delete prompt", "stop prompt"])
    }

    @Test("A row whose sandbox failed to launch says why where another says Disconnected")
    func launchFailureMark() throws {
      let plain = OffscreenWindow(
        SessionRowTestHost(spy: spy, session: session, info: SessionRowInfo(isDisconnected: true))
          .makeView(),
        width: 280, height: 32)
      defer { plain.close() }
      let disconnected = try plain.words(of: "session-row-s").joined(separator: " | ")
      #expect(disconnected.contains("Fix the build, Disconnected,"), "\(disconnected)")

      var info = SessionRowInfo(environment: "Sandbox launch failed", isDisconnected: true)
      info.disconnectedLabel = "Sandbox launch failed: No capacity"
      let failed = OffscreenWindow(
        SessionRowTestHost(spy: spy, session: session, info: info, details: [.environment])
          .makeView(),
        width: 280, height: 32)
      defer { failed.close() }
      let label = try failed.words(of: "session-row-s").joined(separator: " | ")
      #expect(label.contains("Sandbox launch failed: No capacity"), "\(label)")
      #expect(!label.contains("Disconnected"), "\(label)")
      #expect(try failed.shows("Sandbox launch failed"))
    }

    private func statusImage(_ row: SessionRowTestHost) throws -> Data {
      let rendered = try RenderSupport.render(
        width: 280, height: 32, scheme: .light, layout: .regular
      ) { row.makeView(in: $0) }
      return try #require(rendered.image.representation(using: .png, properties: [:]))
    }

    @Test("every attention and quiet state draws differently")
    func statusMarks() throws {
      let spy = spy
      func summary(_ attention: SessionAttentionState) -> SessionSummary {
        SessionSummary(id: "s", title: "T", updatedAt: 0, attention: attention)
      }
      let states: [(String, SessionRowTestHost)] = [
        ("idle", SessionRowTestHost(spy: spy, session: summary(.idle))),
        ("needs you", SessionRowTestHost(spy: spy, session: summary(.needsYou), attention: 1)),
        ("needs you, 3", SessionRowTestHost(spy: spy, session: summary(.needsYou), attention: 3)),
        ("failed", SessionRowTestHost(spy: spy, session: summary(.failed))),
        ("unread", SessionRowTestHost(spy: spy, session: summary(.unread))),
        (
          "disconnected",
          SessionRowTestHost(
            spy: spy, session: summary(.idle), info: SessionRowInfo(isDisconnected: true))
        ),
        (
          "draft",
          SessionRowTestHost(
            spy: spy, session: summary(.idle), info: SessionRowInfo(hasDraft: true))
        ),
        ("muted", SessionRowTestHost(spy: spy, session: muted(summary(.idle)))),
        ("no time", SessionRowTestHost(spy: spy, session: summary(.idle), details: [])),
        (
          "shared",
          SessionRowTestHost(
            spy: spy, session: summary(.idle), info: SessionRowInfo(isShared: true))
        ),
        (
          "details",
          SessionRowTestHost(
            spy: spy, session: summary(.idle),
            info: SessionRowInfo(environment: "laptop", repo: "omnigent", branch: "main"),
            details: [.environment, .repo, .branch])
        ),
        (
          "selecting",
          SessionRowTestHost(spy: spy, session: summary(.idle), isSelecting: true)
        ),
        (
          "checked",
          SessionRowTestHost(spy: spy, session: summary(.idle), isSelecting: true, isChecked: true)
        ),
      ]
      var seen: [Data: String] = [:]
      for (name, row) in states {
        let picture = try statusImage(row)
        #expect(seen[picture] == nil, "\(name) draws the same as \(seen[picture] ?? "")")
        seen[picture] = name
      }
      // A running spinner animates, so it only has to draw.
      _ = try statusImage(SessionRowTestHost(spy: spy, session: summary(.working)))
    }

    private func muted(_ session: SessionSummary) -> SessionSummary {
      var session = session
      session.isMuted = true
      return session
    }

    @Test("a muted row dims and shows a muted bell; work and drafts come first")
    func mutedRow() throws {
      let spy = spy
      let quiet = OffscreenWindow(SessionRowTestHost(spy: spy, session: muted(session)).makeView())
      defer { quiet.close() }
      #expect(try quiet.words(of: "session-row-s").joined().contains("Muted"))
      let images = try [
        SessionRowTestHost(spy: spy, session: muted(session)),
        SessionRowTestHost(spy: spy, session: muted(session), info: SessionRowInfo(hasDraft: true)),
      ].map { row in
        let rendered = try RenderSupport.render(
          width: 280, height: 32, scheme: .light, layout: .regular
        ) { row.makeView(in: $0) }
        return try #require(rendered.image.representation(using: .png, properties: [:]))
      }
      // A draft's pencil takes the bell's place.
      #expect(images[0] != images[1])
    }

  }

  extension SessionListRowTests {
    @Test("Return saves an in-place rename, trimmed; empty, unchanged or long titles don't")
    func inlineEditFinish() {
      let session = SessionSummary(id: "s", title: "Old")
      func finish(_ text: String) -> String? {
        var edit = SidebarInlineEdit()
        edit.begin(session)
        #expect(edit.text == "Old")
        edit.text = text
        let result = edit.finish()
        #expect(edit.session == nil)
        return result?.title
      }
      #expect(finish("  New \n") == "New")
      #expect(finish("") == nil)
      #expect(finish("   ") == nil)
      #expect(finish("Old") == nil)
      #expect(finish(String(repeating: "x", count: SessionDialogs.maxTitleLength + 1)) == nil)
      #expect(finish(String(repeating: "x", count: SessionDialogs.maxTitleLength)) != nil)
      var idle = SidebarInlineEdit()
      #expect(idle.finish() == nil)
    }

    @Test(
      "Focusing the title before deferred focus preserves Return and Escape",
      arguments: [true, false])
    func inlineField(cancel: Bool) async throws {
      let spy = spy
      let edit = NativeValue.local(SidebarInlineEdit())
      edit.value.begin(session)
      let row = SessionRowTestHost(
        spy: spy, session: session,
        rename: SidebarInlineEdit.field(edit, rename: { spy.calls.append("rename \($1)") }))
      let screen = OffscreenWindow(row.makeView(), width: 280, height: 32)
      defer { screen.close() }
      let field = try #require(screen.sidebarTitleField)
      if field.currentEditor() == nil { screen.window.makeFirstResponder(field) }
      let editor = try #require(field.currentEditor() as? NSTextView)
      await screen.settleTasks()
      #expect(edit.value.session?.id == session.id)
      editor.selectAll(nil)
      try screen.type("New name")
      try screen.press(keyCode: cancel ? 53 : 36, characters: cancel ? "\u{1B}" : "\r")
      #expect(spy.calls == (cancel ? [] : ["rename New name"]))
      #expect(edit.value.session == nil)
    }
  }

  extension SessionListRowTests {
    @Test("relative times read as the web's")
    func relativeTime() {
      let now = Date(timeIntervalSince1970: 1_000_000_000)
      func text(_ seconds: TimeInterval) -> String {
        RelativeTime.short(now.addingTimeInterval(-seconds), now: now)
      }
      let day: TimeInterval = 86_400
      #expect(text(-500) == "now")
      #expect(text(59) == "now")
      #expect(text(60) == "1m")
      #expect(text(3_600) == "1h")
      #expect(text(day) == "1d")
      #expect(text(day * 7) == "1w")
      #expect(text(day * 30) == "1mo")
      #expect(text(day * 365) == "1y")
      #expect(RelativeTime.short(.distantPast, now: .distantFuture).hasSuffix("y"))
    }

    @Test("The native session label measures only its visible lines and updates reused rows")
    func nativeLabelReuse() {
      let view = MacSessionRowTextView(frame: .zero)
      var content = SessionRowLabels(title: "Review", unread: false, muted: false)
      view.show(content)
      let single = view.idealSize
      #expect(single.width > 0 && single.height == MacSessionRowTextView.titleHeight)
      content.unread = true
      content.goal = .init(text: "Active · Ship", symbol: "target")
      content.metadata = .init(text: "Work · main", symbol: "folder")
      view.show(content)
      #expect(view.drawnText == "Review\nActive · Ship\nWork · main")
      #expect(view.idealHeight > single.height)
      #expect(view.idealSize.width > single.width)
      #expect(view.idealSize.height == view.idealHeight)
      view.setFrameSize(CGSize(width: 42, height: view.idealSize.height))
      #expect(view.hitTest(CGPoint(x: 2, y: 2)) == nil)
      view.show(.init(title: "Review", unread: false, muted: true))
      #expect(view.drawnText == "Review")
      #expect(view.idealSize == single)
      #expect(view.idealHeight == single.height)
    }

    @Test(
      "The native title draws the live goal and enabled metadata and leaves row actions accessible")
    func nativeLabelInRow() throws {
      var info = SessionRowInfo(environment: "Desktop", repo: "example-repo", branch: "main")
      info.goal = ComposerGoal(objective: "Ship", status: "paused")
      let screen = OffscreenWindow(
        SessionRowTestHost(spy: spy, session: session, info: info, details: [.branch]).makeView(),
        width: 280,
        height: 60)
      defer { screen.close() }
      let label = try #require(screen.allViews.compactMap { $0 as? MacSessionRowTextView }.first)
      #expect(label.drawnText == "Fix the build\nPaused · Ship\nmain")
      let words = try screen.words(of: "session-row-s").joined(separator: " ")
      #expect(words.contains("Goal (Paused): Ship") && words.contains("Branch main"))
      #expect(!words.contains("example-repo"))
    }

    @Test("A narrow row reads its full enabled details and draft to VoiceOver")
    func readsDetailsAndDraft() throws {
      let branch = "feature/branch-with-a-long-name"
      let info = SessionRowInfo(
        environment: "Laptop", repo: "example-repo", branch: branch, hasDraft: true)
      let screen = OffscreenWindow(
        SessionRowTestHost(
          spy: spy, session: session, info: info, details: [.environment, .branch]
        ).makeView(),
        width: 165, height: 32)
      defer { screen.close() }
      let label = try screen.words(of: "session-row-s").joined(separator: " | ")
      for expected in [session.title, "Environment Laptop", "Branch \(branch)", "Draft"] {
        #expect(label.contains(expected), "\(label)")
      }
      #expect(!label.contains("example-repo"), "\(label)")
    }

    @Test(
      "Running rows read unread activity once, with the enabled details", arguments: [false, true])
    func readsCurrentStatus(backgroundOnly: Bool) throws {
      var working = session
      working.attention = .working
      var info = SessionRowInfo(repo: "example-repo", branch: "hidden-branch", hasDraft: true)
      info.backgroundOnly = backgroundOnly
      let screen = OffscreenWindow(
        SessionRowTestHost(spy: spy, session: working, info: info, isUnread: true, details: [.repo])
          .makeView()
      )
      defer { screen.close() }
      let label = try screen.words(of: "session-row-s").joined(separator: " | ")
      #expect(label.contains("Running") == !backgroundOnly, "\(label)")
      #expect(label.components(separatedBy: ", ").count(where: { $0 == "Unread" }) == 1, "\(label)")
      #expect(label.contains("Repo example-repo"), "\(label)")
      #expect(!label.contains("Draft"), "\(label)")
      #expect(!label.contains("hidden-branch"), "\(label)")
    }
  }
#endif
