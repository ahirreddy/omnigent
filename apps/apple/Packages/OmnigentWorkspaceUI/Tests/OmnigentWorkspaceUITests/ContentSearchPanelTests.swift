#if os(macOS)
  import AppKit
  import Foundation
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import SwiftUI
  import Testing

  @testable import OmnigentWorkspaceUI

  /// Content search: the form's toggles and filters, and each result state.
  @MainActor
  @Suite("Content search panel", .serialized)
  struct ContentSearchPanelTests {
    private func hosted(
      _ model: ContentSearchModel, onOpen: @escaping (ContentMatch) -> Void = { _ in }
    ) -> OffscreenWindow<ContentSearchPanel> {
      OffscreenWindow(
        ContentSearchPanel(
          model: model, source: SampleWorkspaceDataSource(), actions: .none, onOpen: onOpen),
        width: 360, height: 480)
    }

    private func queryField(_ screen: OffscreenWindow<ContentSearchPanel>) throws -> NSTextField {
      try #require(screen.allViews.compactMap { $0 as? NSTextField }.first { $0.isEditable })
    }

    /// Match case, regular expression and filters: the first row's controls after the field.
    private func toggles(_ screen: OffscreenWindow<ContentSearchPanel>) throws -> [NSButton] {
      let buttons = screen.allViews.compactMap { $0 as? NSButton }
      return try ["case", "regex", "filters"].map { id in
        try #require(buttons.first { $0.accessibilityIdentifier() == "workspace.search." + id })
      }
    }

    @Test("typing a query and pressing Return searches, then matches show by file")
    func searches() async throws {
      let model = ContentSearchModel(source: SampleWorkspaceDataSource())
      let screen = hosted(model)
      defer { screen.close() }
      #expect(try screen.shows("Search File Contents"))
      try screen.click(try queryField(screen))
      try screen.type("needle")
      #expect(model.query.query == "needle")
      try screen.press(keyCode: 36, characters: "\r")
      #expect(await settle(screen) { model.state.value != nil })
      await flush(screen)
      #expect(model.searchedQuery?.query == "needle")
    }

    @Test("match case and regular expression change the query")
    func toggleOptions() throws {
      let model = ContentSearchModel(source: SampleWorkspaceDataSource())
      let screen = hosted(model)
      defer { screen.close() }
      let buttons = try toggles(screen)
      try #require(buttons.count == 3, "\(screen.controls)")
      try screen.click(buttons[0])
      #expect(model.query.caseSensitive)
      #expect(!model.query.regex)
      try screen.click(buttons[1])
      #expect(model.query.regex)
    }

    @Test("the filter button brings the include and exclude fields, each of which searches")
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
      #expect(model.query.include == "src/**")
      try screen.press(keyCode: 36, characters: "\r")
      #expect(await settle(screen) { model.searchedQuery?.include == "src/**" })
      try screen.click(fields[2])
      try screen.type("*.md")
      #expect(model.query.exclude == "*.md")
      try screen.press(keyCode: 36, characters: "\r")
      #expect(await settle(screen) { model.searchedQuery?.exclude == "*.md" })
      #expect(model.query.hasFilters)
    }

    @Test("results count matches and files, and warn when partial")
    func results() throws {
      let model = WorkspaceSamples.searchedModel()
      let screen = hosted(model)
      defer { screen.close() }
      let result = try #require(model.state.value)
      #expect(
        try screen.shows("\(result.matchCount) results in \(result.files.count) files"))
      let headers = screen.allViews.compactMap { ($0 as? MacSearchFileCell)?.accessibilityLabel() }
      #expect(Set(headers) == Set(result.files.map(\.path)))
      #expect(try !screen.shows("Results are partial."))
      var cut = result
      cut.truncated = true
      let cutModel = ContentSearchModel(source: SampleWorkspaceDataSource())
      cutModel.restore(cut)
      let cutScreen = hosted(cutModel)
      defer { cutScreen.close() }
      #expect(try cutScreen.shows("Results are partial."))
      var warned = result
      warned.warning = "The index is rebuilding."
      let warnedModel = ContentSearchModel(source: SampleWorkspaceDataSource())
      warnedModel.restore(warned)
      let warnedScreen = hosted(warnedModel)
      defer { warnedScreen.close() }
      #expect(try warnedScreen.shows("The index is rebuilding."))
    }

    @Test("no matches names the query, or says the search stopped early")
    func noMatches() throws {
      let model = ContentSearchModel(source: SampleWorkspaceDataSource())
      model.query.query = "zebra"
      model.restore(ContentSearchResult(files: []))
      let screen = hosted(model)
      defer { screen.close() }
      #expect(try screen.shows("No Matches"))
      var stopped = ContentSearchResult(files: [])
      stopped.truncated = true
      let stoppedModel = ContentSearchModel(source: SampleWorkspaceDataSource())
      stoppedModel.restore(stopped)
      let stoppedScreen = hosted(stoppedModel)
      defer { stoppedScreen.close() }
      #expect(try stoppedScreen.shows("The search stopped early"))
    }

    @Test("a failed search shows the server's reason")
    func failure() async throws {
      let source = SampleWorkspaceDataSource()
      source.searchFailure = WorkspaceFailure(.searchFailed, message: "Invalid regex")
      let model = ContentSearchModel(source: source)
      model.query.query = "("
      await model.search()
      let screen = hosted(model)
      defer { screen.close() }
      #expect(try screen.shows("Invalid regex"))
      #expect(try screen.shows("Search Failed"))
    }

    @Test("arrow keys move through the matches and Return opens the selected one")
    func keyboard() async throws {
      let model = WorkspaceSamples.searchedModel()
      var opened: [ContentMatch] = []
      let screen = hosted(model) { opened.append($0) }
      defer { screen.close() }
      let table = try #require(screen.allViews.compactMap { $0 as? SearchResultsTableView }.first)
      let scroll = try #require(table.enclosingScrollView)
      let results = scroll.convert(scroll.bounds, to: screen.host)
      try screen.click(CGPoint(x: results.midX, y: results.maxY - 10))
      try screen.press(keyCode: 125, characters: "\u{F701}")
      await flush(screen)
      let first = try #require(model.selection, "the arrow reached the results")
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

    @Test("a file's header and a match under it each have the path menu, which copies the path")
    func contextMenus() throws {
      SystemSideEffects.reset()
      let model = WorkspaceSamples.searchedModel()
      let first = try #require(model.state.value?.files.first)
      let screen = hosted(model)
      defer { screen.close() }
      let table = try #require(screen.allViews.compactMap { $0 as? SearchResultsTableView }.first)
      let headerRect = table.convert(table.rect(ofRow: 0), to: screen.host)
      let header = CGPoint(x: headerRect.midX, y: headerRect.midY)
      let headerMenu = try #require(try screen.contextMenuUnder(header))
      try screen.choose("Copy Path", in: headerMenu)
      #expect(SystemSideEffects.pasteboard.string(forType: .string) == first.path)
      try screen.choose("Copy Absolute Path", in: headerMenu)
      let absolute = SampleWorkspaceDataSource().absoluteLocation(of: first.path)
      #expect(SystemSideEffects.pasteboard.string(forType: .string) == absolute)
      let matchRect = table.convert(table.rect(ofRow: 1), to: screen.host)
      let match = CGPoint(x: matchRect.midX, y: matchRect.midY)
      let matchMenu = try #require(try screen.contextMenuUnder(match))
      #expect(matchMenu !== headerMenu)
      try screen.choose("Copy Path", in: matchMenu)
      #expect(SystemSideEffects.pasteboard.string(forType: .string) == first.path)
    }
  }
  extension ContentSearchPanelTests {
    @Test("a pinned file header keeps its menu while distant matches stay offscreen")
    func pinnedMenu() async throws {
      SystemSideEffects.reset()
      let model = ContentSearchModel(source: SampleWorkspaceDataSource())
      let groups = (0..<40).map { group in
        let path = "Modules/Folder\(group)/Types.swift"
        let matches = (0..<12).map { line in
          ContentMatch(
            path: path, line: UInt64(line + 1), column: 1, text: "type",
            match: .init(start: 0, end: 4))
        }
        return ContentSearchFile(path: path, matches: matches)
      }
      model.restore(.init(files: groups))
      let screen = hosted(model)
      defer { screen.close() }
      let table = try #require(screen.allViews.compactMap { $0 as? SearchResultsTableView }.first)
      let scroll = try #require(table.enclosingScrollView)
      let header = 20 * 13
      scroll.contentView.scroll(to: .init(x: 0, y: table.rect(ofRow: header + 4).minY))
      scroll.reflectScrolledClipView(scroll.contentView)
      await flush(screen)
      let visible = screen.allViews.compactMap { $0 as? MacSearchMatchCell }
      #expect(visible.count < 40)
      let row = try #require(table.rowView(atRow: header, makeIfNecessary: false))
      #expect(row.isFloating)
      let point = row.convert(.init(x: row.bounds.midX, y: row.bounds.midY), to: screen.host)
      let menu = try #require(try screen.contextMenuUnder(point))
      try screen.choose("Copy Path", in: menu)
      #expect(SystemSideEffects.pasteboard.string(forType: .string) == groups[20].path)
      screen.window.setContentSize(.init(width: 480, height: 590))
      await flush(screen)
      #expect(scroll.frame.width == 480)
      #expect(scroll.frame.maxY <= screen.host.bounds.height)
      let origin = scroll.contentView.bounds.minY
      var updated = groups
      updated[0].matches[0].text = "renamed"
      model.restore(.init(files: updated))
      await flush(screen)
      #expect(abs(scroll.contentView.bounds.minY - origin) < 1)
      let added = ContentMatch(
        path: "More.swift", line: 1, column: 1, text: "type",
        match: .init(start: 0, end: 4))
      updated.append(.init(path: added.path, matches: [added]))
      model.restore(.init(files: updated))
      await flush(screen)
      #expect(abs(scroll.contentView.bounds.minY - origin) < 1)

    }

    @Test("a refreshed match keeps its Unicode highlight, click and accessible action")
    func refreshedMatch() async throws {
      let path = "Sources/Find.swift"
      let model = ContentSearchModel(source: SampleWorkspaceDataSource())
      var match = ContentMatch(
        path: path, line: 12, column: 3, text: "🍐 seed",
        match: TextRange(start: 3, end: 7))
      func publish() { model.restore(.init(files: [.init(path: path, matches: [match])])) }
      publish()
      var opened: [ContentMatch] = []
      let screen = hosted(model) { opened.append($0) }
      defer { screen.close() }
      let table = try #require(screen.allViews.compactMap { $0 as? SearchResultsTableView }.first)
      func row() throws -> MacSearchMatchCell {
        try #require(table.view(atColumn: 0, row: 1, makeIfNecessary: true) as? MacSearchMatchCell)
      }
      let cell = try row()
      let highlighted = unsafe cell.preview.attribute(.backgroundColor, at: 3, effectiveRange: nil)
      #expect(highlighted != nil)
      let font = unsafe cell.preview.attribute(.font, at: 3, effectiveRange: nil) as? NSFont
      #expect(try #require(font).fontDescriptor.symbolicTraits.contains(.bold))

      let emoji = unsafe cell.preview.attribute(.backgroundColor, at: 1, effectiveRange: nil)
      #expect(emoji == nil)
      try screen.click(cell)
      #expect(opened == [match])
      match.text = "refreshed"
      match.match = TextRange(start: 0, end: 200)
      publish()
      await flush(screen)
      let current = try row()
      #expect(table.selectedRow == 1)
      #expect(current.preview.string == match.text)
      let invalid = unsafe current.preview.attribute(.backgroundColor, at: 3, effectiveRange: nil)
      #expect(invalid == nil)
      #expect(current.accessibilityLabel() == "Line 12: refreshed")
      try screen.press(keyCode: 36, characters: "\r")
      #expect(opened.count == 2 && opened.last == match)
      #expect(current.accessibilityPerformPress())
      #expect(opened.count == 3 && opened.last == match)
    }
  }
#endif
