#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import SwiftUI
  import Testing

  @testable import OmnigentWorkspaceUI

  extension FileTreeInteractionTests {
    @Test("resizing the Files inspector keeps the draft, insertion point, and search control")
    func filterResize() async throws {
      let source = ListedSource(FileTreeViewTests.tree)
      let model = await tree(source)
      model.searchDelay = .seconds(60)
      let screen = hosted(model, source)
      defer { screen.close() }
      let field = try #require(
        screen.allViews.compactMap { $0 as? NSTextField }.first {
          $0.accessibilityIdentifier() == "workspace.tree.filter"
        })
      try screen.click(field)
      try screen.type("rst")
      let editor = try #require(field.currentEditor() as? NSTextView)
      editor.setSelectedRange(NSRange(location: 1, length: 1))
      let initialWidth = field.frame.width
      screen.window.setContentSize(CGSize(width: 590, height: 320))
      screen.settle()
      #expect(field.frame.width > initialWidth)
      #expect(field.currentEditor() === editor)
      #expect(editor.selectedRange() == NSRange(location: 1, length: 1))
      try screen.type("u")
      #expect(model.filter == "rut")
      editor.setMarkedText(
        "に", selectedRange: NSRange(location: 1, length: 0),
        replacementRange: NSRange(location: NSNotFound, length: 0))
      screen.window.setContentSize(CGSize(width: 310, height: 320))
      screen.settle()
      #expect(editor.hasMarkedText())
      editor.unmarkText()
    }

    @Test("the Files search field leads the buttons in a right-to-left inspector")
    func filterDirection() async throws {
      let source = ListedSource(FileTreeViewTests.tree)
      let model = await tree(source)
      let screen = OffscreenWindow(
        FileTreeView(model: model, source: source, actions: .none)
          .environment(\.layoutDirection, .rightToLeft), width: 300, height: 320)
      defer { screen.close() }
      let field = try #require(
        screen.allViews.compactMap { $0 as? NSTextField }.first {
          $0.accessibilityIdentifier() == "workspace.tree.filter"
        })
      let filterButton = try #require(
        screen.appKitButtons.first {
          $0.accessibilityIdentifier() == "workspace.tree.searchFilters"
        })
      #expect(
        field.convert(field.bounds, to: screen.host).minX
          >= filterButton.convert(filterButton.bounds, to: screen.host).maxX)
    }
  }
#endif
