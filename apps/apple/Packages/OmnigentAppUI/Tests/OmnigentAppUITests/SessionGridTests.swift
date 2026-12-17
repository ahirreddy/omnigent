import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentTestSupport
import OmnigentUIComponents
import OmnigentViewTesting
import Testing

@testable import OmnigentAppUI

@MainActor
@Suite("Independent session grids")
struct SessionGridTests {
  @Test("A named grid connects both sessions, follows focus and reopens only for its account")
  func restoreAndFocus() throws {
    let defaults = try scratchDefaults()
    let tabs = SessionTabGroups()
    tabs.gridLibrary = SessionGridLibrary(defaults: defaults)
    tabs.show(.session("a"))
    tabs.gridSplit("b", beside: "a", edge: .right)
    #expect(tabs.savedGrids.isEmpty)
    tabs.useGrids(account: "viewer-one")
    tabs.setViewMode(.terminal, for: "a")
    tabs.gridSplit("b", beside: "a", edge: .right)
    let id = try #require(tabs.currentGrid?.id)
    #expect(tabs.currentGrid?.sessions == ["a", "b"])
    #expect(tabs.liveSessionIDs.isSuperset(of: ["a", "b"]))
    #expect(tabs.currentSessionID == "b")
    tabs.shownPanel.value = true
    tabs.focusGridCell("a")
    #expect(tabs.currentSessionID == "a")
    #expect(tabs.shownPanel.value)
    tabs.shownPanel.value = false
    tabs.focusGridCell("b")
    #expect(tabs.shownPanel.value, "the other session's explicit open choice survives")
    tabs.focusGridCell("a")
    #expect(!tabs.shownPanel.value, "the first session stays closed")
    tabs.renameGrid(id, to: "  Investigation  ")
    let restored = SessionTabGroups()
    restored.gridLibrary = SessionGridLibrary(defaults: defaults)
    restored.useGrids(account: "viewer-two")
    #expect(restored.savedGrids.isEmpty)
    restored.useGrids(account: "viewer-one")
    restored.show(.grid(id))
    #expect(restored.currentGrid?.name == "Investigation")
    #expect(restored.currentSessionID == "a")
    #expect(restored.viewMode("a") == .terminal)
    restored.stepGridCell(1)
    #expect(restored.currentSessionID == "b")
  }

  @Test("Splits, swaps and closure operate on the grid without closing its sessions")
  func arrangeAndClose() throws {
    let tabs = SessionTabGroups()
    tabs.gridLibrary = SessionGridLibrary(defaults: try scratchDefaults())
    tabs.useGrids(account: "viewer")
    tabs.show(.session("a"))
    tabs.gridSplit("b", beside: "a", edge: .left)
    tabs.gridSplit("c", beside: "a", edge: .above)
    tabs.gridSplit("d", beside: "c", edge: .below)
    tabs.gridSplit("e", beside: "a", edge: .right)
    #expect(tabs.currentGrid?.sessions == ["b", "c", "d", "a"])
    tabs.moveGridCell("a", beside: "b", edge: nil)
    #expect(tabs.currentGrid?.sessions == ["a", "c", "d", "b"])
    tabs.focusGridCell("d")
    tabs.shownPanel.value = true
    tabs.removeSessions(["d"])
    #expect(tabs.currentSessionID == "c")
    #expect(tabs.shownPanel.value)
    #expect(tabs.currentGrid?.lastActive == "c")
    #expect(tabs.currentGrid?.sessions == ["a", "c", "b"])
    tabs.removeGridCell("c")
    #expect(tabs.currentSessionID == "b")
    #expect(tabs.shownPanel.value)
    #expect(tabs.currentGrid?.lastActive == "b")
    tabs.moveGridCell("a", beside: "b", edge: .below)
    #expect(
      tabs.currentGrid?.layout
        == .split(axis: .rows, ratio: 0.5, first: .pane("b"), second: .pane("a")))
    tabs.removeGridCell("b")
    #expect(tabs.page == .session("a"))
    #expect(tabs.savedGrids.isEmpty)
    #expect(!tabs.history.back.contains { if case .grid = $0 { true } else { false } })
    #expect(tabs.group("b").tabs.first?.content == .chat(sessionID: "b"))
  }
}

#if os(macOS)
  import AppKit

  extension ConnectedWindowFlowTests {
    private func renameGrid(in screen: OffscreenWindow<NSView>, to title: String) async throws {
      try await settle(screen, until: "the grid title") {
        screen.drawnViews.contains { $0.accessibilityIdentifier() == "session-grid-name" }
      }
      try screen.click(center(of: "session-grid-name", in: screen))
      try await settle(screen, until: "the grid name editor") { screen.window.attachedSheet != nil }
      let candidate = screen.drawnViews.compactMap { $0 as? NSTextField }.first(where: \.isEditable)
      let field = try #require(candidate)
      field.selectText(nil)
      try screen.type(title)
      try screen.press(keyCode: 36, characters: "\r")
      try await settle(screen, until: "the saved grid") { screen.window.attachedSheet == nil }
    }

    @Test(
      "The sidebar opens two live sessions in a named grid and the workspace follows its active chat"
    )
    func openIndependentGrid() async throws {
      let server = threeSessionServer()
      server.route(
        "/v1/info",
        .json(
          #"{"single_user":true,"accounts_enabled":false,"features":{"grid_sessions_display_ui":true}}"#
        ))
      let mounted = try await mounted(server)
      defer { mounted.screen.close() }
      let tabs = mounted.session.tabs
      try await settle(mounted.screen, until: "the grid menu") {
        mounted.view.sessionListActions.openInGrid != nil
      }
      let split = try #require(mounted.view.sessionListActions.openInGrid)
      split("conv_b", "conv_a", .right)
      let grid = try #require(tabs.currentGrid)
      defer { tabs.deleteGrid(grid.id) }
      try await settle(mounted.screen, until: "both live chats") {
        mounted.session.openSessionIDs.isSuperset(of: ["conv_a", "conv_b"])
          && mounted.selection.page == .grid(grid.id)
      }
      try await renameGrid(in: mounted.screen, to: "Workspace comparison")
      try await settle(mounted.screen, untilShowing: "Workspace comparison")
      tabs.focusGridCell("conv_a")
      #expect(tabs.currentSessionID == "conv_a")
      tabs.shownPanel.value = true
      tabs.focusGridCell("conv_b")
      #expect(tabs.shownPanel.value)
      #expect(tabs.currentSessionID == "conv_b")
      #expect(mounted.view.sidebarState.gridSessions == ["conv_a", "conv_b"])
      try mounted.screen.click(center(of: "grid-pane-expand-conv_a", in: mounted.screen))
      #expect(tabs.page == .session("conv_a"))
      tabs.show(.grid(grid.id))
      #expect(tabs.currentGrid?.name == "Workspace comparison")

      let screen = mounted.screen
      try screen.click(center(of: "grid-pane-title-conv_a", in: screen))
      #expect(tabs.currentSessionID == "conv_a")
      try screen.click(center(of: "arrange-panes", in: screen))
      try await settle(screen, until: "the grid removal action") {
        screen.drawnViews.compactMap { $0 as? NSButton }.contains {
          $0.cell?.accessibilityIdentifier() == "arrange-close-pane"
            && $0.cell?.accessibilityLabel() == "Remove from Grid"
            && !$0.isHiddenOrHasHiddenAncestor
        }
      }
      try screen.click(center(of: "arrange-pane-conv_b", in: screen))
      try screen.click(center(of: "arrange-close-pane", in: screen))
      try await settle(screen, until: "the surviving conversation") {
        screen.window.attachedSheet == nil && tabs.page == .session("conv_a")
      }
      #expect(tabs.group("conv_b").tabs.first?.content == .chat(sessionID: "conv_b"))
    }
  }
#endif
