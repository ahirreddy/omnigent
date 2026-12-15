#if os(iOS)
  import OmnigentViewTesting
  import Testing
  import UIKit

  @testable import OmnigentUIComponents

  @Suite("Touch command palette", .serialized)
  @MainActor
  struct MobilePaletteViewTests {
    @Test(
      "Session search reuses native rows and activates the currently displayed result",
      arguments: [393, 1024])
    func searchResults(width: Int) async throws {
      let sessions = sessions()
      let state = PaletteViewState(
        scope: "Local", sessions: sessions, servers: [], hasNextRequest: false)
      var opened: [PaletteTarget] = []
      let palette = CommandPalette(state: state, commands: [], findsSessions: true) {
        opened.append($0)
      }
      let screen = try InProcessWindow(
        view: palette, width: CGFloat(width), height: 852,
        horizontalSizeClass: width == 393 ? .compact : .regular)
      defer { screen.close() }
      await draw(screen)
      let table = try #require(
        screen.views(UITableView.self).first { $0.accessibilityIdentifier == "palette-results" })
      #expect(table.numberOfRows(inSection: 0) == sessions.count)
      let initialCells = Set(table.visibleCells.map(ObjectIdentifier.init))
      #expect(!initialCells.isEmpty && initialCells.count < 40)
      let first = try #require(
        table.cellForRow(at: IndexPath(row: 0, section: 0)) as? MobilePaletteCell)
      #expect(first.accessibilityTraits.contains(.selected))
      #expect(first.accessibilityLabel?.contains("Project: Example") == true)
      #expect(first.accessibilityLabel?.contains("Nested under: Parent") == true)
      let disabled = try #require(
        table.cellForRow(at: IndexPath(row: 1, section: 0)) as? MobilePaletteCell)
      #expect(disabled.bounds.height >= Theme.Control.target)
      #expect(disabled.accessibilityTraits.contains(.notEnabled))
      #expect(!disabled.accessibilityActivate())
      for row in [60, 120] {
        table.scrollToRow(at: IndexPath(row: row, section: 0), at: .top, animated: false)
        table.layoutIfNeeded()
      }
      #expect(!initialCells.isDisjoint(with: table.visibleCells.map(ObjectIdentifier.init)))
      let path = IndexPath(row: 120, section: 0)
      let reused = try #require(table.cellForRow(at: path) as? MobilePaletteCell)
      #expect(reused.accessibilityIdentifier == "palette-result-s120")
      #expect(reused.accessibilityActivate())
      #expect(opened == [.session("120")])

      let field = try #require(screen.views(UISearchTextField.self).first)
      #expect(field.isFirstResponder)
      field.insertText("Release")
      await draw(screen)
      #expect(table.numberOfRows(inSection: 0) == 2)
      let selected = try #require(
        table.cellForRow(at: IndexPath(row: 0, section: 0)) as? MobilePaletteCell)
      #expect(selected.accessibilityTraits.contains(.selected))
      #expect(field.isFirstResponder)
      let controller = try #require(table.delegate as? MobilePaletteController)
      controller.tableView(table, performPrimaryActionForRowAt: IndexPath(row: 0, section: 0))
      #expect(opened == [.session("120"), .session("0")])
    }

    @Test("The native search field keeps marked text while matches change")
    func composedSearch() async throws {
      let state = PaletteViewState(scope: "Local", sessions: sessions())
      var opened: [PaletteTarget] = []
      let screen = try InProcessWindow(
        view: CommandPalette(state: state, commands: [], findsSessions: true) { opened.append($0) })
      defer { screen.close() }
      await draw(screen)
      let field = try #require(screen.views(UISearchTextField.self).first)
      #expect(field.accessibilityIdentifier == "palette-search")
      field.insertText("Rel")
      field.setMarkedText("ease", selectedRange: NSRange(location: 4, length: 0))
      await draw(screen)
      #expect(field.text(in: try #require(field.markedTextRange)) == "ease")
      let delegate = try #require(field.delegate)
      #expect(delegate.textFieldShouldReturn?(field) == false)
      #expect(field.markedTextRange == nil)
      #expect(opened.isEmpty)
      await draw(screen)
      #expect(field.isFirstResponder)
      #expect(field.text == "Release")
      #expect(screen.shows("palette-result-s0"))
      #expect(delegate.textFieldShouldReturn?(field) == true)
      #expect(opened == [.session("0")])
    }

    @Test("Server results share retry and paging actions with the palette")
    func searchStatus() async throws {
      let state = PaletteViewState(scope: "Local", sessions: [], servers: [], hasNextRequest: false)
      var requests: [Int] = []
      let palette = CommandPalette(
        state: state, commands: [], initialQuery: "issue",
        search: { _, limit in
          requests.append(limit)
          if requests.count == 1 { return PaletteSearchResults(failure: "Offline") }
          var matches = PaletteSearchResults(titles: [
            PaletteEntry(
              id: "server", title: "Issue from server", symbol: "bubble.left",
              target: .session("server"))
          ])
          matches.hasMore = requests.count == 2
          return matches
        }, perform: { _ in })
      let screen = try InProcessWindow(view: palette)
      defer { screen.close() }
      func wait(for id: String) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        repeat { await draw(screen) } while !screen.shows(id) && ContinuousClock.now < deadline
        _ = try screen.element(id)
      }
      try await wait(for: "palette-search-retry")
      let retry = try #require(
        screen.views(UIButton.self).first {
          $0.accessibilityIdentifier == "palette-search-retry"
        })
      #expect(retry.title(for: .normal) == "Retry")
      try await screen.activate("palette-search-retry")
      try await wait(for: "palette-show-more")
      #expect(screen.shows("palette-result-server"))
      try await screen.activate("palette-show-more")
      let deadline = ContinuousClock.now + .seconds(3)
      repeat { await draw(screen) } while requests.count < 3 && ContinuousClock.now < deadline
      let pageSize = PaletteResults.searchPageSize
      #expect(requests == [pageSize, pageSize, 2 * pageSize])
      #expect(screen.shows("palette-result-server"))
      #expect(!screen.shows("palette-show-more"))
    }

    @Test("Scope and session actions keep the mounted search field and restore its query")
    func navigation() async throws {
      let state = PaletteViewState(scope: "Local", sessions: sessions())
      let palette = CommandPalette(
        state: state, commands: [], findsSessions: true, initialQuery: "Release",
        sessionActions: { _ in [] }, perform: { _ in })
      let screen = try InProcessWindow(
        view: palette, width: 320, height: 852,
        horizontalSizeClass: .compact)
      screen.window.traitOverrides.preferredContentSizeCategory = .accessibilityLarge
      defer { screen.close() }
      await draw(screen)
      let field = try #require(screen.views(UISearchTextField.self).first)
      let table = try #require(screen.views(UITableView.self).first)
      let controller = try #require(table.delegate as? MobilePaletteController)
      #expect(controller.parent is MobileCommandPalette)
      let actions = try #require(
        screen.views(UIButton.self).first {
          $0.accessibilityIdentifier == "palette-show-actions"
        })
      #expect(!actions.isHidden && actions.bounds.height >= 44)
      #expect(actions.accessibilityActivate())
      await draw(screen)
      #expect(screen.views(UISearchTextField.self).first === field)
      #expect(field.isFirstResponder && field.text?.isEmpty == true)
      let empty = try #require(screen.views(UIContentUnavailableView.self).first)
      #expect(
        (empty.configuration as? UIContentUnavailableConfiguration)?.text
          == "No actions for this session")
      try await screen.activate("palette-back")
      await draw(screen)
      #expect(field.isFirstResponder && field.text == "Release")
      #expect(screen.views(UIContentUnavailableView.self).isEmpty)
      let scope = try #require(screen.views(UISegmentedControl.self).first)
      scope.selectedSegmentIndex = try #require(PaletteScope.allCases.firstIndex(of: .servers))
      scope.sendActions(for: .valueChanged)
      await draw(screen)
      #expect(field.placeholder == "Find a server")
      #expect(field.text == "Release")
      #expect(screen.views(UIContentUnavailableView.self).count == 1)
    }

    private func sessions() -> [PaletteEntry] {
      var sessions = (0..<240).map { index in
        PaletteEntry(
          id: "s\(index)", title: "Session \(index)", symbol: "bubble.left",
          target: .session("\(index)"))
      }
      sessions[0].title = "Release plan"
      sessions[0].breadcrumb = PaletteBreadcrumb(project: "Example", parent: "Parent")
      sessions[1].title = "Release notes"
      sessions[1].isEnabled = false
      return sessions
    }

    private func draw(_ screen: InProcessWindow) async {
      screen.controller.view.setNeedsLayout()
      screen.controller.view.layoutIfNeeded()
      await screen.settle()
    }
  }
#endif
