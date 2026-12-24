#if os(macOS)
  import AppKit
  import Foundation
  import OmnigentCoreFFI
  import OmnigentViewTesting
  import Testing

  @testable import OmnigentWorkspaceUI

  /// Content search panel: queries, case/regex toggles, include/exclude filters, keyboard
  /// navigation, and context menu actions.
  @MainActor
  @Suite("Content search panel", .serialized)
  struct ContentSearchPanelTests {
    private func hosted(
      _ model: ContentSearchModel, onOpen: @escaping (ContentMatch) -> Void = { _ in }
    ) -> OffscreenWindow<NSView> {
      OffscreenWindow(
        ContentSearchPanel(
          model: model, source: SampleWorkspaceDataSource(), actions: .none, onOpen: onOpen
        ).makeView(),
        width: 360, height: 480)
    }

    private func queryField(_ screen: OffscreenWindow<NSView>) throws -> NSTextField {
      try #require(screen.allViews.compactMap { $0 as? NSTextField }.first { $0.isEditable })
    }

    private func toggles(_ screen: OffscreenWindow<NSView>) throws -> [NSButton] {
      let buttons = screen.allViews.compactMap { $0 as? NSButton }
      return try ["case", "regex", "filters"].map { id in
        try #require(buttons.first { $0.accessibilityIdentifier() == "workspace.search." + id })
      }
    }

    @Test("typing a query and pressing Return searches; case and regex toggles update the query")
    func searchAndToggles() async throws {
      let model = ContentSearchModel(source: SampleWorkspaceDataSource())
      let screen = hosted(model)
      defer { screen.close() }
      let buttons = try toggles(screen)
      try screen.click(buttons[0])
      try screen.click(buttons[1])
      #expect(model.query.caseSensitive && model.query.regex)
      try screen.click(try queryField(screen))
      try screen.type("needle")
      try screen.press(keyCode: 36, characters: "\r")
      #expect(await settle(screen) { model.searchedQuery?.query == "needle" })
    }

    @Test("include and exclude filters narrow searches")
    func filters() async throws {
      let model = ContentSearchModel(source: SampleWorkspaceDataSource())
      let screen = hosted(model)
      defer { screen.close() }
      try screen.click(toggles(screen)[2])
      #expect(model.showsFilters)
      await flush(screen)
      let fields = screen.allViews.compactMap { $0 as? NSTextField }.filter(\.isEditable)
        .sorted { $0.convert($0.bounds, to: nil).minY > $1.convert($1.bounds, to: nil).minY }
      try #require(fields.count == 3)
      model.query.query = "needle"
      try screen.click(fields[1])
      try screen.type("src/**")
      try screen.press(keyCode: 36, characters: "\r")
      #expect(await settle(screen) { model.searchedQuery?.include == ["src/**"] })
      try screen.click(fields[2])
      try screen.type("*.md")
      try screen.press(keyCode: 36, characters: "\r")
      #expect(await settle(screen) { model.searchedQuery?.exclude == ["*.md"] })
      #expect(model.query.hasFilters)
    }

    @Test("arrow keys move through matches and Return opens the selected match")
    func keyboard() async throws {
      let model = WorkspaceSamples.searchedModel()
      var opened: [ContentMatch] = []
      let screen = hosted(model) { opened.append($0) }
      defer { screen.close() }
      let table = try #require(screen.allViews.compactMap { $0 as? NSTableView }.first)
      let scroll = try #require(table.enclosingScrollView)
      let results = scroll.convert(scroll.bounds, to: screen.host)
      try screen.click(CGPoint(x: results.midX, y: results.maxY - 10))
      try screen.press(keyCode: 125, characters: "\u{F701}")
      await flush(screen)
      let first = try #require(model.selection)
      try screen.press(keyCode: 125, characters: "\u{F701}")
      await flush(screen)
      #expect(model.selection != first)
      try screen.press(keyCode: 126, characters: "\u{F700}")
      await flush(screen)
      #expect(model.selection == first)
      try screen.press(keyCode: 36, characters: "\r")
      await flush(screen)
      #expect(opened.map(\.id) == [first])
    }

    @Test("file header and match rows copy their relative and absolute paths")
    func contextMenus() throws {
      SystemSideEffects.reset()
      let model = WorkspaceSamples.searchedModel()
      let first = try #require(model.state.value?.files.first)
      let screen = hosted(model)
      defer { screen.close() }
      let table = try #require(screen.allViews.compactMap { $0 as? NSTableView }.first)
      let headerRect = table.convert(table.rect(ofRow: 0), to: screen.host)
      let headerMenu = try #require(
        try screen.contextMenuUnder(CGPoint(x: headerRect.midX, y: headerRect.midY)))
      try screen.choose("Copy Absolute Path", in: headerMenu)
      #expect(
        SystemSideEffects.pasteboard.string(forType: .string)
          == SampleWorkspaceDataSource().absoluteLocation(of: first.path))
      let matchRect = table.convert(table.rect(ofRow: 1), to: screen.host)
      let matchMenu = try #require(
        try screen.contextMenuUnder(CGPoint(x: matchRect.midX, y: matchRect.midY)))
      try screen.choose("Copy Path", in: matchMenu)
      #expect(SystemSideEffects.pasteboard.string(forType: .string) == first.path)
    }
  }
#endif
