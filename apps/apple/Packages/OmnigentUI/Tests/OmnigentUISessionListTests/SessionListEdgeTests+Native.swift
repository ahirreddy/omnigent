#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import SwiftUI
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  extension SessionListEdgeTests {
    @Test("Checking and unchecking a mounted session keeps its native row and keyboard selection")
    func nativeChecking() async throws {
      let spy = SidebarSpy(SidebarFixture.state)
      spy.selection = .session("beta")
      let screen = OffscreenWindow(
        SidebarHarness(spy: spy).environment(\.usesAppKitSidebarRows, true), width: 320, height: 800
      )
      defer { screen.close() }
      let table = try #require(screen.list as? MacSidebarListView)
      await screen.settleTasks()
      let index = SidebarFixture.betaRow
      let cell = try #require(
        table.view(atColumn: 0, row: index, makeIfNecessary: false) as? MacSidebarSessionCell)
      let select = try screen.withAccessibilityTree {
        try #require(try screen.listElement("toggle-selection-mode") as? NSButton)
      }
      select.performClick(nil)
      #expect(
        await screen.waitUntil { cell.face.editing.isSelecting && !cell.face.editing.checked })
      #expect(cell.hosted == nil && !cell.face.isAccessibilitySelected())
      try screen.clickRow(index)
      #expect(await screen.waitUntil { cell.face.editing.checked })
      #expect(cell.face.isAccessibilitySelected())
      try screen.clickRow(index)
      #expect(
        await screen.waitUntil { cell.face.editing.isSelecting && !cell.face.editing.checked })
      #expect(!cell.face.isAccessibilitySelected() && spy.selection == .session("beta"))
      #expect(table.view(atColumn: 0, row: index, makeIfNecessary: false) === cell)
    }

    @Test(
      "The mounted native title field keeps its draft through live updates and ends once",
      arguments: [EndRename.submit, .cancel, .blur])
    func nativeTitleEditing(end: EndRename) async throws {
      let spy = SidebarSpy(SidebarFixture.state)
      let screen = OffscreenWindow(
        SidebarHarness(spy: spy).environment(\.usesAppKitSidebarRows, true), width: 320, height: 800
      )
      defer { screen.close() }
      let table = try #require(screen.list as? MacSidebarListView)
      let index = SidebarFixture.betaRow
      let cell = try #require(
        table.view(atColumn: 0, row: index, makeIfNecessary: true) as? MacSidebarSessionCell)
      let point = try screen.center(ofRow: index)
      try screen.click(point, clickCount: 1)
      try screen.click(point, clickCount: 2)
      #expect(await screen.waitUntil { cell.face.editing.field?.currentEditor() != nil })
      let field = try #require(cell.face.editing.field)
      let editor = try #require(field.currentEditor() as? NSTextView)
      #expect(cell.hosted == nil && field.accessibilityIdentifier() == "session-row-rename-field")
      editor.selectAll(nil)
      try screen.type("  Edited  ")
      let caret = editor.selectedRange()
      spy.state.list.now = .now
      await screen.settleTasks()
      #expect(field.currentEditor() === editor && editor.selectedRange() == caret)
      #expect(editor.string == "  Edited  ")
      switch end {
      case .submit: try screen.press(keyCode: 36, characters: "\r")
      case .cancel: try screen.press(keyCode: 53, characters: "\u{1B}")
      case .blur: screen.window.makeFirstResponder(table)
      }
      #expect(await screen.waitUntil { cell.face.editing.field == nil })
      #expect(
        spy.calls.filter { $0.hasPrefix("rename ") }
          == (end == .cancel ? [] : ["rename beta Edited"]))
      #expect(screen.window.firstResponder === table)
      #expect(cell.hosted == nil && !cell.face.labels.isEditingTitle)
    }

    enum EndRename: CaseIterable, Sendable { case submit, cancel, blur }
  }
#endif
