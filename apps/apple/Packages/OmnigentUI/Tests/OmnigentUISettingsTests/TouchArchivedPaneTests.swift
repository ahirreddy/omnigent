#if os(iOS)
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing
  import UIKit

  @testable import OmnigentUIComponents

  @Suite("Archived sessions on iPhone and iPad", .serialized)
  @MainActor
  struct TouchArchivedPaneTests {
    private func archiveTable(in screen: InProcessWindow) throws -> UITableView {
      try #require(
        screen.views(UITableView.self).first {
          $0.accessibilityIdentifier == "archived-sessions-list"
        })
    }

    private func choose(_ title: String, from id: String, in screen: InProcessWindow) async throws {
      let button = try #require(screen.element(id) as? UIButton)
      #expect(button.showsMenuAsPrimaryAction && button.bounds.height >= 44)
      let action = try #require(button.menu?.children.first { $0.title == title } as? UIAction)
      button.sendAction(action)
      await screen.settle()
      let current = try #require(screen.element(id) as? UIButton)
      #expect(current.accessibilityValue == title)
      #expect(
        current.menu?.children.compactMap { $0 as? UIAction }.filter {
          $0.state == .on
        }.map(\.title) == [title])
    }

    @Test("Retention and bulk actions follow the displayed project and session ownership")
    func archiveControls() async throws {
      let suite = "settings-archived-\(UUID())"
      let store = try #require(UserDefaults(suiteName: suite))
      defer { store.removePersistentDomain(forName: suite) }
      var calls: [String] = []
      var actions = ServerSettingsActions()
      actions.delete = { calls.append("delete \($0)") }
      actions.unarchive = { calls.append(contentsOf: $0) }
      actions.openSession = { calls.append("open \($0)") }
      let pane = ArchivedSessionsPane(
        sessions: [
          SessionSummary(id: "mine", title: "Mine"), SessionSummary(id: "shared", title: "Shared"),
        ],
        info: [
          "mine": ArchivedSessionInfo(archivedAt: 0, canDelete: true),
          "shared": ArchivedSessionInfo(projectID: "team", archivedAt: 0, canDelete: false),
        ],
        projects: [SettingChoice(id: "team", title: "Team")], hasMore: true, actions: actions)
      let screen = try InProcessWindow(
        view: pane.makeView(in: NativeViewContext().setting(\.settingsDefaults, store)), width: 393,
        height: 780)
      defer { screen.close() }
      await screen.settle()
      let table = try archiveTable(in: screen)
      let path = IndexPath(row: 0, section: 0)
      #expect(table.cellForRow(at: path) is TouchArchivedHeaderCell)
      let height = table.rectForRow(at: path).height
      try await choose("After 7 days", from: "settings.archived.retention", in: screen)
      #expect(store.string(forKey: ArchivedRetention.key) == "7")
      #expect(table.rectForRow(at: path).height > height)
      #expect(screen.shows("1 session on loaded pages past the 7-day retention"))
      try await screen.activate("settings.archived.select-all")
      #expect(try screen.isEnabled("settings.archived.delete"))
      try await choose("Team", from: "settings.archived.project", in: screen)
      #expect(!screen.shows("settings.archived.delete-expired"))
      #expect(try !screen.isEnabled("settings.archived.delete"))
      #expect(
        try screen.element("settings.archived.select-all").accessibilityTraits.contains(.selected))
      try await screen.activate("settings.archived.unarchive")
      #expect(calls == ["shared"])
      #expect(try !screen.isEnabled("settings.archived.unarchive"))
    }

    private func verifyProtectedRow(
      _ table: UITableView, at shifted: IndexPath, oldDelete delete: UIContextualAction
    ) throws {
      let delegate = try #require(table.delegate)
      let current = try #require(table.cellForRow(at: shifted))
      var allowed = true
      delete.handler(delete, current) { allowed = $0 }
      #expect(!allowed)
      let updated = try #require(
        delegate.tableView?(table, trailingSwipeActionsConfigurationForRowAt: shifted))
      #expect(updated.actions.map(\.title) == ["Unarchive"])
    }

    private func selectRecycledRow(in screen: InProcessWindow) async throws {
      let select = try #require(
        screen.views(UIButton.self).first { $0.accessibilityLabel == "Select Archived 191" })
      #expect(select.frame.width >= 44 && select.frame.height >= 44)
      select.sendActions(for: .touchUpInside)
      await screen.settle()
      #expect(select.accessibilityTraits.contains(.selected))
    }

    @Test("Read-only archives retain selection and reflow long titles for accessibility")
    func readOnlyAccessibility() async throws {
      let title = String(repeating: "Accessible session title ", count: 4)
      let pane = ArchivedSessionsPane(
        sessions: [
          SessionSummary(id: "shared", title: title, workspace: "Workspace", agentName: "Agent")
        ],
        info: [:], projects: [], hasMore: false, actions: ServerSettingsActions())
      let screen = try InProcessWindow(view: pane.makeView(in: .init()), width: 393, height: 700)
      defer { screen.close() }
      await screen.settle()
      let table = try archiveTable(in: screen)
      let path = IndexPath(row: 0, section: 1)
      func displayedTitle() throws -> UILabel {
        try #require(screen.views(UILabel.self).first { $0.text == title && $0.window != nil })
      }
      let initialFontSize = try displayedTitle().font.pointSize
      let initialHeight = table.rectForRow(at: path).height
      let delegate = try #require(table.delegate)
      #expect(
        delegate.tableView?(table, trailingSwipeActionsConfigurationForRowAt: path) == nil)
      #expect(
        delegate.tableView?(table, contextMenuConfigurationForRowAt: path, point: .zero)
          == nil)
      let select = try #require(
        screen.views(UIButton.self).first { $0.accessibilityLabel == "Select " + title })
      select.sendActions(for: .touchUpInside)
      await screen.settle()
      #expect(select.accessibilityTraits.contains(.selected))
      #expect(
        screen.views(UIButton.self).filter { !$0.isHidden }.allSatisfy {
          $0.accessibilityLabel != "Unarchive " + title
            && $0.accessibilityLabel != "Delete " + title
        })
      screen.window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraLarge
      await screen.settle()
      let currentFontSize = try displayedTitle().font.pointSize
      #if targetEnvironment(macCatalyst)
        if currentFontSize == initialFontSize {
          #expect(table.rectForRow(at: path).height >= initialHeight)
          return
        }
      #endif
      #expect(currentFontSize > initialFontSize)
      #expect(table.rectForRow(at: path).height > initialHeight)
    }

    private func replaceVisiblePage(_ sessions: inout [SessionSummary], in table: UITableView)
      throws
    {
      let firstVisible = try #require(table.indexPathsForVisibleRows?.min())
      sessions.remove(at: firstVisible.row)
      sessions.insert(
        contentsOf: (0..<5).map { SessionSummary(id: "new\($0)", title: "New") }, at: 0)
    }

    @Test(
      "A recycled row keeps its actions and reading position through an archive refresh",
      arguments: [false, true])
    func recycledRow(regular: Bool) async throws {
      var sessions = (0..<240).map { SessionSummary(id: "s\($0)", title: "Archived \($0)") }
      var info: [String: ArchivedSessionInfo] = [:]
      var calls: [String] = []
      var actions = ServerSettingsActions()
      actions.unarchive = { calls.append(contentsOf: $0) }
      actions.openSession = { calls.append("open \($0)") }
      actions.delete = { calls.append("delete \($0)") }
      actions.loadMoreArchived = { calls.append("more") }
      func pane() -> ArchivedSessionsPane {
        ArchivedSessionsPane(
          sessions: sessions, info: info, projects: [], hasMore: true, actions: actions)
      }
      let host = pane().makeView(in: .init())
      let screen = try InProcessWindow(
        view: host, width: regular ? 950 : 393, height: 650,
        horizontalSizeClass: regular ? .regular : .compact)
      defer { screen.close() }
      await screen.settle()
      let table = try archiveTable(in: screen)
      #expect(table.numberOfSections == 3 && table.numberOfRows(inSection: 1) == 240)
      let path = IndexPath(row: 191, section: 1)
      table.scrollToRow(at: path, at: .middle, animated: false)
      await screen.settle()
      let offset = table.rectForRow(at: path).minY - table.contentOffset.y
      let delegate = try #require(table.delegate)
      let swipe = try #require(
        delegate.tableView?(table, trailingSwipeActionsConfigurationForRowAt: path))
      let delete = try #require(swipe.actions.first { $0.style == .destructive })
      try await selectRecycledRow(in: screen)
      try replaceVisiblePage(&sessions, in: table)
      info["s191"] = ArchivedSessionInfo(archivedAt: 0, canDelete: false)
      #expect(pane().refresh(host))
      await screen.settle()
      let shifted = IndexPath(row: 195, section: 1)
      #expect(abs(table.rectForRow(at: shifted).minY - table.contentOffset.y - offset) <= 1)
      try verifyProtectedRow(table, at: shifted, oldDelete: delete)
      #expect(calls.isEmpty)
      let button = try #require(
        screen.views(UIButton.self).first { $0.accessibilityLabel == "Unarchive Archived 191" })
      button.sendActions(for: .touchUpInside)
      #expect(calls == ["s191", "open s191"])
      #expect(table.visibleCells.count < 30)
      let last = IndexPath(row: 0, section: 2)
      #expect(delegate.tableView?(table, willSelectRowAt: shifted) == nil)
      table.scrollToRow(at: last, at: .bottom, animated: false)
      await screen.settle()
      delegate.tableView?(table, didSelectRowAt: last)
      #expect(calls.last == "more")
    }
  }
#endif
