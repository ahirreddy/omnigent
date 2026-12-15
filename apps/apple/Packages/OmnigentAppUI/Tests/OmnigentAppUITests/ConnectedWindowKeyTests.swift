import AppKit
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentTestSupport
import OmnigentUIComponents
import OmnigentViewTesting
import Testing

@testable import OmnigentAppUI

/// Key equivalents the mounted window answers itself, with no menu item behind them.
extension ConnectedWindowFlowTests {
  /// Three sessions, the first two pinned.
  private func pinnedServer() -> AppServer {
    let server = threeSessionServer()
    let rows = ["conv_a", "conv_b", "conv_c"].enumerated().map { index, id in
      let row = sessionRow(id, host: "mac", workspace: "/work/\(id)", updatedAt: Int64(30 - index))
      guard id != "conv_c" else { return row }
      return #"{"pinned":true,"labels":{"omnigent.pinned":"1"},"# + row.dropFirst()
    }
    server.route(
      "/v1/sessions", method: "GET",
      .json(#"{"object":"list","data":[\#(rows.joined(separator: ","))],"has_more":false}"#))
    return server
  }

  private func pressPinned(_ digit: String, keyCode: UInt16, in mounted: Mounted) throws -> Bool {
    try pressShortcut(
      mounted.screen, keyCode: keyCode, characters: digit, modifiers: [.command, .control])
  }

  @Test("The recent-session picker updates in place and cancels when its window loses focus")
  func recentSessionsOverlay() async throws {
    let mounted = try await mounted(pinnedServer())
    defer { mounted.screen.close() }
    let switcher = mounted.view.recentSessionsSwitching
    defer { switcher.stop() }
    var context = NativeViewContext()
    let preferences = try scratchDefaults()
    context.settingsDefaults = preferences
    context.presentationAnchor = mounted.screen.host
    switcher.update(&context, window: mounted.view)
    let account = try #require(mounted.session.connection.connectedServer?.accountId)
    #expect(RecentSessionVisits.read(account: account, defaults: preferences).first == "conv_a")
    let chooser = try #require(context.paletteRecentSessions?.choose)
    chooser()
    let identifier = "recent-sessions-switcher"
    func overlay() -> NSView? {
      mounted.screen.drawnViews.first { $0.accessibilityIdentifier() == identifier }
    }
    try await settle(mounted.screen, until: "the recent sessions") { overlay() != nil }
    let panel = try #require(overlay())
    context.recentSessions?.step(1)
    #expect(overlay() === panel)
    NotificationCenter.default.post(
      name: NSWindow.didResignKeyNotification, object: mounted.screen.window)
    #expect(overlay() == nil)
    #expect(mounted.selection.page == .session("conv_a"))
  }

  @Test("Control-Command-digit opens the sidebar's session in that place, pins first")
  func numberedSessionKeys() async throws {
    let mounted = try await mounted(pinnedServer(), page: nil)
    defer { mounted.screen.close() }
    let numbered = SidebarNavigationOrder.numberedIDs(mounted.view.sidebarState)
    try #require(
      Set(numbered.prefix(2)) == ["conv_a", "conv_b"], "the pins come first: \(numbered)")

    #expect(try pressPinned("2", keyCode: 19, in: mounted))
    try await settle(mounted.screen, until: "the second place") {
      mounted.selection.page == .session(numbered[1])
    }
    #expect(try pressPinned("1", keyCode: 18, in: mounted))
    try await settle(mounted.screen, until: "the first place") {
      mounted.selection.page == .session(numbered[0])
    }
    guard numbered.count == 3 else { return }
    #expect(try pressPinned("3", keyCode: 20, in: mounted))
    try await settle(mounted.screen, until: "the unpinned session") {
      mounted.selection.page == .session("conv_c")
    }
    // The fourth place has no session: the key is taken, and the window stays where it is.
    #expect(try pressPinned("4", keyCode: 21, in: mounted))
    try await Task.sleep(for: .milliseconds(100))
    #expect(mounted.selection.page == .session("conv_c"))
  }
}
