#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import SwiftUI
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  extension SidebarLiveTests {
    @Test("Hover controls keep their views and act on the session currently shown")
    func nativeHoverActions() {
      _ = NSApplication.shared
      let spy = SidebarSpy(SidebarFixture.state)
      let controls = MacSidebarSessionControls(frame: .zero)
      func show(_ session: SessionSummary, quickActions: Bool = true, limit: Bool = false) {
        let menu = SessionRowMenu(
          session: session, isUnread: false, isShared: false, pinLimitReached: limit,
          projects: [], actions: spy.sessionActions, rename: {}, confirmDelete: {},
          confirmLeave: {}, confirmStop: {})
        controls.show(menu, quickActions: quickActions, in: EnvironmentValues())
      }
      let first = SessionSummary(id: "first", title: "First")
      show(first, limit: true)
      #expect(!controls.pin.isEnabled && !controls.pin.isHidden)
      let pin = controls.pin
      let archive = controls.archive
      show(first, quickActions: false)
      #expect(pin.isHidden && archive.isHidden)
      let second = SessionSummary(id: "second", title: "Second", isPinned: true)
      show(second, limit: true)
      #expect(controls.pin === pin && controls.archive === archive)
      #expect(pin.isEnabled && !archive.isHidden)
      pin.performClick(nil)
      archive.performClick(nil)
      #expect(spy.calls == ["pin second false", "archive second true"])
    }

    func checkActivities(
      _ cell: MacSidebarSessionCell, source: SidebarLiveSource, sessionID: String,
      settle: () async -> Void
    ) async throws {
      source.rows[sessionID]?.session.attention = .working
      await settle()
      let mark = try #require(cell.face.activity)
      #expect(cell.hosted == nil && mark.marker == .working)
      #expect(cell.face.accessibilityLabel()?.contains("Running") == true)
      source.rows[sessionID]?.info.backgroundOnly = true
      await settle()
      #expect(mark.marker == .background)
      source.rows[sessionID]?.isUnread = true
      await settle()
      #expect(mark.marker == .unread)
      source.rows[sessionID]?.session.attention = .needsYou
      source.rows[sessionID]?.requests = 1
      await settle()
      #expect(cell.hosted == nil && cell.face.activity === mark)
      let one = mark.idealSize
      source.rows[sessionID]?.requests = 3
      await settle()
      #expect(mark.marker == .needsYou(requests: 3) && mark.idealSize.width > one.width)
      #expect(cell.face.accessibilityLabel()?.contains("Needs you, 3 requests") == true)
      #expect(cell.face.labels.drawnText.contains("Finish the index"))
      source.rows[sessionID]?.session.attention = .failed
      await settle()
      #expect(cell.face.activity === mark && mark.marker == .failed)
      source.rows[sessionID]?.isUnread = false
    }

    @Test("A mounted session’s native hover control pins its row on click")
    func nativeHoverClick() throws {
      let state = SidebarViewState(
        list: SessionListViewState(sessions: [SessionSummary(id: "beta", title: "Beta")]))
      let spy = SidebarSpy(state)
      let screen = OffscreenWindow(
        SidebarHarness(spy: spy, actions: spy.actions).environment(\.usesAppKitSidebarRows, true),
        width: 340, height: 800)
      defer { screen.close() }
      let cell = try #require(screen.allViews.compactMap { $0 as? MacSidebarSessionCell }.first)
      let table = try #require(screen.list)
      let point = try screen.center(ofRow: table.row(for: cell))
      let area = try #require(
        cell.trackingAreas.first { $0.options.contains(.mouseEnteredAndExited) })
      #expect(area.owner === cell)
      let event = unsafe NSEvent.enterExitEvent(
        with: .mouseEntered, location: screen.host.convert(point, to: nil), modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: screen.window.windowNumber,
        context: nil, eventNumber: 1, trackingNumber: 0, userData: nil)
      cell.mouseEntered(with: try #require(event))
      screen.settle()
      let hovered = try #require(cell.face.controls)
      try screen.click(hovered.pin)
      #expect(spy.calls == ["pin beta true"])
      #expect(cell.hosted == nil)
    }
  }
#endif
