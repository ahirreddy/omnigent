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

    func checkNativeHover<Content: View>(
      _ cell: MacSidebarSessionCell, in screen: OffscreenWindow<Content>, spy: SidebarSpy
    ) throws {
      let table = try #require(screen.list)
      try screen.hover(try screen.center(ofRow: table.row(for: cell)))
      let hovered = try #require(cell.face.controls)
      try screen.click(hovered.pin)
      #expect(spy.calls == ["pin beta true", "pin beta true"])
      #expect(cell.hosted == nil)
    }
  }
#endif
