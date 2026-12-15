#if os(macOS)
  import AppKit
  import CoreTransferable
  import OmnigentViewTesting
  import OmnigentPlatform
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
      func bar(_ id: String, _ mode: SessionViewMode?) -> SessionGridPaneBar {
        SessionGridPaneBar(
          cell: SidebarGrid(id: id, title: "Session \(id)"), number: 2, grid: "one",
          account: "viewer",
          focused: true, mode: mode, select: { calls.append("focus \(id)") },
          switchMode: { calls.append("\($0.rawValue) \(id)") },
          expand: { calls.append("expand \(id)") }, remove: { calls.append("remove \(id)") }
        )
      }
      var context = NativeViewContext()
      let view = bar("a", .chat).makeView(in: context)
      let screen = OffscreenWindow(view, width: 190, height: 40)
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
      context.isRightToLeft = true
      bar("b", .terminal).update(view, in: context)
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
      context.isRightToLeft = false
      bar("c", nil).update(view, in: context)
      screen.settle()
      #expect(mode.isHidden)
      #expect(remove.toolTip == "Remove Session c from this grid")
    }

    @Test("A cell swaps at the center, splits at an edge, and cannot cross grids or accounts")
    func dropTargets() {
      var calls: [String] = []
      let surface = SessionGridDropView(content: NSView())
      surface.frame = CGRect(x: 0, y: 0, width: 320, height: 240)
      surface.configure(
        account: "viewer", grid: "one",
        move: { calls.append("\($0) \($1?.rawValue ?? "swap")") },
        split: { calls.append("\($0) \($1.rawValue)") })
      let center = CGPoint(x: 160, y: 120)
      let left = CGPoint(x: 4, y: 120)
      let cell = GridCellDrag(id: "first", grid: "one", account: "viewer")
      #expect(surface.perform(cell, at: center))
      #expect(surface.perform(cell, at: left))
      #expect(
        !surface.perform(GridCellDrag(id: "other", grid: "two", account: "viewer"), at: center))
      #expect(
        !surface.perform(GridCellDrag(id: "other", grid: "one", account: "guest"), at: center))
      #expect(!surface.perform(GridSessionDrag(id: "other", account: "guest"), at: left))
      let session = GridSessionDrag(id: "second", account: "viewer")
      #expect(surface.perform(session, at: left))
      surface.configure(account: "viewer", acceptsSessions: false) { _, _ in
        calls.append("unexpected")
      }
      #expect(!surface.perform(session, at: left))
      #expect(!surface.perform(cell, at: center))
      #expect(calls == ["first swap", "first left", "second left"])
    }

    @Test("A drag publishes the current grid and account, and disappears when the account leaves")
    func draggedPane() async throws {
      func bar(_ id: String, _ grid: String, account: String?) -> SessionGridPaneBar {
        SessionGridPaneBar(
          cell: SidebarGrid(id: id, title: id), number: nil, grid: grid, account: account,
          focused: false, mode: nil, select: {}, switchMode: { _ in }, expand: {}, remove: {})
      }
      let view = bar("a", "one", account: "first").makeView()
      let screen = OffscreenWindow(view, width: 220, height: 40)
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
      bar("b", "two", account: "second").update(view, in: .init())
      screen.settle()
      let next = try await payload()
      #expect(next.id == "b" && next.grid == "two" && next.account == "second")
      bar("b", "two", account: nil).update(view, in: .init())
      screen.settle()
      #expect(button.draggingItem() == nil)
    }
  }
#endif
