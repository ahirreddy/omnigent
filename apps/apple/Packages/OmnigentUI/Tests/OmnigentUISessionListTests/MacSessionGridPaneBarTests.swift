#if os(macOS)
  import AppKit
  import CoreTransferable
  import OmnigentViewTesting
  import SwiftUI
  import Testing
  import UniformTypeIdentifiers

  @testable import OmnigentUIComponents

  @Suite("Saved grid pane header", .serialized) @MainActor
  struct MacSessionGridPaneBarTests {
    @Test(
      "Mouse and accessibility actions follow the current pane, terminal mode and reading direction"
    )
    func actions() throws {
      var calls: [String] = []
      func bar(_ id: String, _ mode: SessionViewMode?, direction: LayoutDirection) -> AnyView {
        AnyView(
          SessionGridPaneBar(
            cell: SidebarGrid(id: id, title: "Session \(id)"), number: 2, grid: "one",
            account: "viewer",
            focused: true, mode: mode, select: { calls.append("focus \(id)") },
            switchMode: { calls.append("\($0.rawValue) \(id)") },
            expand: { calls.append("expand \(id)") }, remove: { calls.append("remove \(id)") }
          )
          .environment(\.layoutDirection, direction))
      }
      let screen = OffscreenWindow(bar("a", .chat, direction: .leftToRight), width: 190, height: 40)
      defer { screen.close() }
      func button(_ action: String, _ id: String) throws -> NSButton {
        try #require(
          screen.drawnViews.compactMap { $0 as? NSButton }.first {
            $0.accessibilityIdentifier() == "grid-pane-\(action)-\(id)"
          })
      }
      let title = try button("title", "a")
      let mode = try button("mode", "a")
      let expand = try button("expand", "a")
      let remove = try button("remove", "a")
      #expect(
        title.frame.maxX <= mode.frame.minX && mode.frame.maxX <= expand.frame.minX
          && expand.frame.maxX <= remove.frame.minX)
      #expect(title.accessibilityLabel() == "Pane 2, Session a")
      try screen.click(title)
      try screen.click(mode)
      screen.host.rootView = bar("b", .terminal, direction: .rightToLeft)
      screen.settle()
      #expect(try button("title", "b") === title)
      #expect(try button("mode", "b") === mode)
      #expect(
        title.frame.minX >= mode.frame.maxX && mode.frame.minX >= expand.frame.maxX
          && expand.frame.minX >= remove.frame.maxX)
      #expect(mode.accessibilityLabel() == "Chat")
      #expect(mode.accessibilityPerformPress())
      try screen.click(expand)
      #expect(remove.accessibilityPerformPress())
      #expect(calls == ["focus a", "terminal a", "chat b", "expand b", "remove b"])
      screen.host.rootView = bar("c", nil, direction: .leftToRight)
      screen.settle()
      #expect(mode.isHidden)
      #expect(remove.toolTip == "Remove Session c from this grid")
    }

    @Test("A drag publishes the current grid and account, and disappears when the account leaves")
    func draggedPane() async throws {
      func bar(_ id: String, _ grid: String, account: String?) -> AnyView {
        AnyView(
          SessionGridPaneBar(
            cell: SidebarGrid(id: id, title: id), number: nil, grid: grid, account: account,
            focused: false, mode: nil, select: {}, switchMode: { _ in }, expand: {}, remove: {}))
      }
      let screen = OffscreenWindow(bar("a", "one", account: "first"), width: 220, height: 40)
      defer { screen.close() }
      let button = try #require(screen.drawnViews.compactMap { $0 as? MacGridPaneTitle }.first)
      func payload() async throws -> GridCellDrag {
        let pasteboard = try #require(button.draggingItem()?.item as? NSPasteboardItem)
        let data = try #require(pasteboard.data(forType: .init(UTType.gridCell.identifier)))
        let provider = NSItemProvider()
        provider.registerDataRepresentation(for: .gridCell, visibility: .ownProcess) { finish in
          finish(data, nil)
          return nil
        }
        return try await withCheckedThrowingContinuation { continuation in
          _ = provider.loadTransferable(type: GridCellDrag.self) { continuation.resume(with: $0) }
        }
      }
      let first = try await payload()
      #expect(first.id == "a" && first.grid == "one" && first.account == "first")
      screen.host.rootView = bar("b", "two", account: "second")
      screen.settle()
      let next = try await payload()
      #expect(next.id == "b" && next.grid == "two" && next.account == "second")
      screen.host.rootView = bar("b", "two", account: nil)
      screen.settle()
      #expect(button.draggingItem() == nil)
    }
  }
#endif
