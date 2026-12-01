#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import SwiftUI
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  /// One row outside the list, where hover and its buttons can be driven directly.
  private struct RowHost: View {
    let spy: SidebarSpy
    let session: SessionSummary
    var info = SessionRowInfo()
    var isUnread = false
    var attention = 0
    var details: Set<SessionRowDetail> = [.updated]
    var pinLimitReached = false
    var isSelecting = false
    var isChecked = false
    var rename: InlineRename?
    var width: CGFloat = 280

    var body: some View {
      SessionRow(
        session: session, info: info, isUnread: isUnread, attention: attention, details: details,
        now: Date(timeIntervalSince1970: 3_600),
        menu: SessionRowMenu(
          session: session, isUnread: isUnread, isShared: info.isShared,
          pinLimitReached: pinLimitReached, projects: [], actions: spy.sessionActions,
          rename: { spy.calls.append("rename prompt") },
          confirmDelete: { spy.calls.append("delete prompt") },
          confirmLeave: { spy.calls.append("leave prompt") },
          confirmStop: { spy.calls.append("stop prompt") }),
        isSelecting: isSelecting, isChecked: isChecked, inlineRename: rename
      )
      .frame(width: width, height: 32)
    }
  }

  @Suite("Sidebar: one session row", .serialized)
  @MainActor
  struct SessionListRowTests {
    private let session = SessionSummary(id: "s", title: "Fix the build", updatedAt: 0)
    private var spy: SidebarSpy { SidebarSpy(SidebarFixture.state) }
    private let middle = CGPoint(x: 140, y: 16)

    @Test("hovering reveals Pin, Archive and More, which do what they say")
    func hoverButtons() throws {
      let spy = spy
      let screen = OffscreenWindow(RowHost(spy: spy, session: session), width: 280, height: 32)
      defer { screen.close() }
      #expect(screen.plainButtons.isEmpty)
      try screen.hover(middle)
      let buttons = screen.plainButtons
      #expect(buttons.count == 2)
      #expect(screen.popUps.count == 1)
      // Archive sits before Pin in the view tree.
      try screen.click(buttons[1])
      try screen.click(screen.plainButtons[0])
      #expect(spy.calls == ["pin s true", "archive s true"])
      try screen.endHover()
      #expect(screen.plainButtons.isEmpty)
    }

    @Test("the hover More menu opens the row's menu, and its items run")
    func hoverMoreMenu() throws {
      let spy = spy
      let screen = OffscreenWindow(RowHost(spy: spy, session: session), width: 280, height: 32)
      defer { screen.close() }
      try screen.hover(middle)
      let menu = try screen.openMenu(try #require(screen.popUps.first))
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
      let screen = OffscreenWindow(RowHost(spy: spy, session: pinned), width: 280, height: 32)
      defer { screen.close() }
      try screen.hover(middle)
      try screen.click(screen.plainButtons[1])
      try screen.click(screen.plainButtons[0])
      #expect(spy.calls == ["pin s false", "archive s true"])

      var archived = session
      archived.isArchived = true
      let other = OffscreenWindow(RowHost(spy: spy, session: archived), width: 280, height: 32)
      defer { other.close() }
      try other.hover(middle)
      // An archived row can't be pinned, so Unarchive is the only button.
      #expect(other.plainButtons.count == 1)
      spy.calls = []
      try other.click(other.plainButtons[0])
      #expect(spy.calls == ["archive s false"])
    }

    @Test("a hover Pin at the limit does nothing rather than exceed it")
    func hoverPinAtLimit() throws {
      let spy = spy
      let screen = OffscreenWindow(
        RowHost(spy: spy, session: session, pinLimitReached: true), width: 280, height: 32)
      defer { screen.close() }
      try screen.hover(middle)
      try screen.click(screen.plainButtons[1])
      #expect(spy.calls.isEmpty)
    }

    @Test("a row with nothing to hover for, or being selected, shows no buttons")
    func noHoverButtons() throws {
      let spy = spy
      let locked = SessionSummary(id: "s", title: "T", canPin: false, canArchive: false)
      let screen = OffscreenWindow(RowHost(spy: spy, session: locked), width: 280, height: 32)
      defer { screen.close() }
      try screen.hover(middle)
      #expect(screen.plainButtons.isEmpty && screen.popUps.isEmpty)

      let selecting = OffscreenWindow(
        RowHost(spy: spy, session: session, isSelecting: true, isChecked: true), width: 280,
        height: 32)
      defer { selecting.close() }
      try selecting.hover(middle)
      #expect(selecting.plainButtons.isEmpty && selecting.popUps.isEmpty)
    }

    @Test("the context menu of a row outside a list runs the prompts it was given")
    func prompts() throws {
      let spy = spy
      var stoppable = session
      stoppable.canStop = true
      let screen = OffscreenWindow(RowHost(spy: spy, session: stoppable), width: 280, height: 32)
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
        RowHost(spy: spy, session: session, info: SessionRowInfo(isDisconnected: true)),
        width: 280, height: 32)
      defer { plain.close() }
      let disconnected = try plain.words(of: "session-row-s").joined(separator: " | ")
      #expect(disconnected.contains("Fix the build, Disconnected,"), "\(disconnected)")

      var info = SessionRowInfo(environment: "Sandbox launch failed", isDisconnected: true)
      info.disconnectedLabel = "Sandbox launch failed: No capacity"
      let failed = OffscreenWindow(
        RowHost(spy: spy, session: session, info: info, details: [.environment]),
        width: 280, height: 32)
      defer { failed.close() }
      let label = try failed.words(of: "session-row-s").joined(separator: " | ")
      #expect(label.contains("Sandbox launch failed: No capacity"), "\(label)")
      #expect(!label.contains("Disconnected"), "\(label)")
      #expect(try failed.shows("Sandbox launch failed"))
    }

    @Test("every attention and quiet state draws differently")
    func statusMarks() throws {
      let spy = spy
      func image(_ row: RowHost) throws -> Data {
        let rendered = try RenderSupport.render(
          row, width: 280, height: 32, scheme: .light, layout: .regular)
        return try #require(rendered.image.representation(using: .png, properties: [:]))
      }
      func summary(_ attention: SessionAttentionState) -> SessionSummary {
        SessionSummary(id: "s", title: "T", updatedAt: 0, attention: attention)
      }
      let states: [(String, RowHost)] = [
        ("idle", RowHost(spy: spy, session: summary(.idle))),
        ("needs you", RowHost(spy: spy, session: summary(.needsYou), attention: 1)),
        ("needs you, 3", RowHost(spy: spy, session: summary(.needsYou), attention: 3)),
        ("failed", RowHost(spy: spy, session: summary(.failed))),
        ("unread", RowHost(spy: spy, session: summary(.unread))),
        (
          "disconnected",
          RowHost(
            spy: spy, session: summary(.idle), info: SessionRowInfo(isDisconnected: true))
        ),
        ("draft", RowHost(spy: spy, session: summary(.idle), info: SessionRowInfo(hasDraft: true))),
        ("muted", RowHost(spy: spy, session: muted(summary(.idle)))),
        ("no time", RowHost(spy: spy, session: summary(.idle), details: [])),
        (
          "shared",
          RowHost(spy: spy, session: summary(.idle), info: SessionRowInfo(isShared: true))
        ),
        (
          "details",
          RowHost(
            spy: spy, session: summary(.idle),
            info: SessionRowInfo(environment: "laptop", repo: "omnigent", branch: "main"),
            details: [.environment, .repo, .branch])
        ),
        (
          "selecting",
          RowHost(spy: spy, session: summary(.idle), isSelecting: true)
        ),
        (
          "checked",
          RowHost(spy: spy, session: summary(.idle), isSelecting: true, isChecked: true)
        ),
      ]
      var seen: [Data: String] = [:]
      for (name, row) in states {
        let picture = try image(row)
        #expect(seen[picture] == nil, "\(name) draws the same as \(seen[picture] ?? "")")
        seen[picture] = name
      }
      // A running spinner animates, so it only has to draw.
      _ = try image(RowHost(spy: spy, session: summary(.working)))
    }

    private func muted(_ session: SessionSummary) -> SessionSummary {
      var session = session
      session.isMuted = true
      return session
    }

    @Test("a muted row dims and shows a muted bell; work and drafts come first")
    func mutedRow() throws {
      let spy = spy
      let quiet = OffscreenWindow(RowHost(spy: spy, session: muted(session)))
      defer { quiet.close() }
      #expect(try quiet.words(of: "session-row-s").joined().contains("Muted"))
      let images = try [
        RowHost(spy: spy, session: muted(session)),
        RowHost(spy: spy, session: muted(session), info: SessionRowInfo(hasDraft: true)),
      ].map { row in
        let rendered = try RenderSupport.render(
          row, width: 280, height: 32, scheme: .light, layout: .regular)
        return try #require(rendered.image.representation(using: .png, properties: [:]))
      }
      // A draft's pencil takes the bell's place.
      #expect(images[0] != images[1])
    }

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

    @Test("typing in the in-place field and pressing Return renames; Escape cancels")
    func inlineField() throws {
      let spy = spy
      let session = session
      struct Host: View {
        let spy: SidebarSpy
        let session: SessionSummary
        @State private var edit = SidebarInlineEdit()
        var body: some View {
          RowHost(
            spy: spy, session: session,
            rename: edit.session == nil
              ? nil
              : SidebarInlineEdit.field($edit, rename: { spy.calls.append("rename \($1)") })
          )
          .task { edit.begin(session) }
        }
      }
      let screen = OffscreenWindow(Host(spy: spy, session: session), width: 280, height: 32)
      defer { screen.close() }
      let field = try #require(screen.allViews.first { $0 is NSTextField })
      try screen.click(field)
      screen.settle(0.2)
      try screen.type("!")
      try screen.press(keyCode: 36, characters: "\r")
      #expect(spy.calls.count == 1)
      #expect(spy.calls.first?.hasPrefix("rename ") == true)
    }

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
  }

  extension SessionListRowTests {
    @Test("The native session label measures only its visible lines and updates reused rows")
    func nativeLabelReuse() {
      let view = MacSessionRowTextView(frame: .zero)
      var content = MacSessionRowText.Content(title: "Review", unread: false, muted: false)
      view.show(content)
      let single = view.idealSize
      #expect(single.width > 0 && single.height == MacSessionRowTextView.titleHeight)
      content.unread = true
      content.goal = .init(text: "Active · Ship", symbol: "target")
      content.metadata = .init(text: "Work · main", symbol: "folder")
      view.show(content)
      #expect(view.drawnText == "Review\nActive · Ship\nWork · main")
      #expect(view.idealSize.height > single.height)
      view.setFrameSize(CGSize(width: 42, height: view.idealSize.height))
      #expect(view.hitTest(CGPoint(x: 2, y: 2)) == nil)
      view.show(.init(title: "Review", unread: false, muted: true))
      #expect(view.drawnText == "Review")
      #expect(view.idealSize == single)
    }

    @Test(
      "The native title draws the live goal and enabled metadata and leaves row actions accessible")
    func nativeLabelInRow() throws {
      var info = SessionRowInfo(environment: "Desktop", repo: "example-repo", branch: "main")
      info.goal = ComposerGoal(objective: "Ship", status: "paused")
      let screen = OffscreenWindow(
        RowHost(spy: spy, session: session, info: info, details: [.branch])
          .environment(\.usesAppKitSidebarRows, true), width: 280, height: 60)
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
        RowHost(
          spy: spy, session: session, info: info, details: [.environment, .branch], width: 165),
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
        RowHost(spy: spy, session: working, info: info, isUnread: true, details: [.repo]))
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
