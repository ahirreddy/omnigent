#if os(iOS)
  import OmnigentViewTesting
  import Testing
  import UIKit

  @testable import OmnigentBrowser

  @MainActor @Suite(.serialized)
  struct MobileHistoryTests {
    @Test func selectionAndActionsFollowTheVisit() async throws {
      let (environment, _) = try makeEnvironment(engine: .system)
      let profile = try environment.profiles.create(name: "Work", color: .blue)
      let model = environment.makeTab(profileID: profile.id)
      let store = environment.history(for: profile.id)
      let other = environment.history(for: environment.profiles.defaultProfileID)
      let target = try testURL("https://example.org/selected")
      let newer = try testURL("https://example.org/newer")
      let start = Date(timeIntervalSince1970: 1_743_120_000)
      other.recordVisit(url: target, title: "Other profile", at: start)
      store.recordVisit(url: target, title: "Selected page", at: start)
      let id = try #require(store.visits.first?.id)
      var child: BrowserTabModel?
      var dismissals = 0
      var cleared = 0
      environment.onOpenTab = { newTab, _ in child = newTab }
      model.activate()
      let screen = try InProcessWindow(
        controller: BrowserHistoryController(
          sheet: MobileBrowserHistorySheet(
            store: store,
            open: { url, newTab in
              if newTab {
                environment.openTab(url: url, profileID: profile.id, opener: model)
              } else {
                model.load(url)
              }
            }, clearData: { cleared += 1 }, dismiss: { dismissals += 1 })))
      defer { screen.close() }
      await screen.settle()
      let table = try #require(screen.views(MobileHistoryTable.self).first)
      let remove = try #require(
        screen.views(UIButton.self).first { $0.currentTitle == "Remove Selected" })
      let accessible = try await openNewTabFromMovedVisit(id, table: table, screen: screen) {
        store.recordVisit(url: newer, title: "New", at: start.addingTimeInterval(60))
      }
      #expect(remove.isEnabled)
      #expect(child?.profileID == profile.id)
      #expect(child?.url == target)
      #expect(dismissals == 0)
      let open = try #require(accessible.first { $0.name == "Open" })
      #expect(open.actionHandler?(open) == true)
      #expect((model.tab as? FakeTab)?.loads.last == target)
      #expect(dismissals == 1)
      remove.sendActions(for: .primaryActionTriggered)
      #expect(!store.visits.contains { $0.id == id })
      #expect(!remove.isEnabled)
      #expect(other.visits.map(\.title) == ["Other profile"])
      try clearData(in: screen)
      #expect(cleared == 1)
    }

    private func clearData(in screen: InProcessWindow) throws {
      let clear = try #require(
        screen.views(UIButton.self).first { $0.accessibilityIdentifier == "browser.history.clear" })
      clear.sendActions(for: .primaryActionTriggered)
    }

    private func openNewTabFromMovedVisit(
      _ id: UUID, table: MobileHistoryTable, screen: InProcessWindow, insert: () -> Void
    ) async throws -> [UIAccessibilityCustomAction] {
      let first = IndexPath(row: 0, section: 0)
      table.selectRow(at: first, animated: false, scrollPosition: .none)
      table.tableView(table, didSelectRowAt: first)
      #expect(table.selection == [id])
      let configuration = try #require(
        table.tableView(table, contextMenuConfigurationForRowAt: first, point: .zero))
      let menuID = try #require(configuration.identifier as? UUID)
      #expect(menuID == id)
      let actions = table.menu(for: menuID).children.compactMap { $0 as? UIAction }
      #expect(actions.map(\.title) == ["Open", "Open in New Tab", "Remove from History"])
      insert()
      await screen.settle()
      let moved = IndexPath(row: 1, section: 0)
      #expect(table.indexPathsForSelectedRows == [moved])
      let cell = try #require(table.cellForRow(at: moved))
      let accessible = try #require(cell.accessibilityCustomActions)
      #expect(accessible.map(\.name) == actions.map(\.title))
      let openTab = try #require(actions.first { $0.title == "Open in New Tab" })
      let control = UIControl()
      control.addAction(openTab, for: .primaryActionTriggered)
      control.sendActions(for: .primaryActionTriggered)
      return accessible
    }

    @Test func searchAndAccessibilitySizes() async throws {
      let store = BrowserHistoryStore(fileURL: nil)
      let url = try testURL("https://example.org/long-visit-address")
      let title = "A long visit title that wraps across multiple lines in large text"
      store.recordVisit(url: url, title: title)
      let screen = try InProcessWindow(
        controller: BrowserHistoryController(
          sheet: MobileBrowserHistorySheet(
            store: store, open: { _, _ in }, clearData: nil, dismiss: {})),
        width: 320)
      defer { screen.close() }
      await screen.settle()
      let table = try #require(screen.views(MobileHistoryTable.self).first)
      let search = try #require(screen.views(UITextField.self).first)
      let first = IndexPath(row: 0, section: 0)
      let originalHeight = table.rectForRow(at: first).height
      #expect(search.becomeFirstResponder())
      search.text = "absent"
      search.sendActions(for: .editingChanged)
      await screen.settle()
      #expect(table.numberOfSections == 0)
      #expect(
        ((table.backgroundView as? UIContentUnavailableView)?.configuration
          as? UIContentUnavailableConfiguration)?.text == "No Matches")
      search.text = "long"
      search.sendActions(for: .editingChanged)
      #expect(search.isFirstResponder)
      search.resignFirstResponder()
      screen.window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
      await screen.settle()
      #expect(screen.views(UITextField.self).first === search)
      #expect(search.text == "long")
      let cell = try #require(table.cellForRow(at: first))
      #expect(cell.bounds.height > originalHeight * 2)
      #expect(cell.accessibilityLabel?.contains(title) == true)
      #expect(cell.accessibilityLabel?.contains("example.org/long-visit-address") == true)
      let action = try #require(
        cell.accessibilityCustomActions?.first { $0.name == "Remove from History" })
      #expect(action.actionHandler?(action) == true)
      #expect(store.visits.isEmpty)
      search.text = ""
      search.sendActions(for: .editingChanged)
      await screen.settle()
      #expect(
        ((table.backgroundView as? UIContentUnavailableView)?.configuration
          as? UIContentUnavailableConfiguration)?.text == "No History")
    }
  }
#endif
