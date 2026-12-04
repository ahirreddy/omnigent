#if os(iOS)
  import OmnigentViewTesting
  import SwiftUI
  import Testing
  import UIKit

  @testable import OmnigentUIComponents

  @MainActor
  @Suite("Mobile keyboard shortcuts", .serialized)
  struct MobileShortcutGuideTests {
    @Test(
      "The shortcut sheet reuses cells and reflects the current capabilities",
      arguments: [false, true])
    func capabilities(regular: Bool) async throws {
      let host = UIHostingController(rootView: KeyboardShortcutsSheet(terminalSplit: true))
      let screen = try InProcessWindow(
        controller: host, width: regular ? 900 : 393, height: 640,
        horizontalSizeClass: regular ? .regular : .compact)
      defer { screen.close() }
      await screen.settle()
      let table = try #require(
        screen.views(UITableView.self).first { $0.accessibilityIdentifier == "keyboard-shortcuts" })
      let controller = try #require(table.delegate as? MobileShortcutGuide.Controller)
      let groups = ShortcutGuide.groups(
        submitWithCommandReturn: false, isMac: false, terminalSplit: regular)
      #expect(
        controller.navigationItem.rightBarButtonItem?.accessibilityIdentifier == "shortcuts-done")
      #expect(table.numberOfSections == groups.count)
      for (index, group) in groups.enumerated() {
        #expect(table.numberOfRows(inSection: index) == group.rows.count)
      }
      let general = try #require(groups.firstIndex { $0.id == "General" })
      let chat = try #require(groups.firstIndex { $0.id == "In chats" })
      let send = IndexPath(row: 0, section: chat)
      table.scrollToRow(at: send, at: .top, animated: false)
      await screen.settle()
      let cell = try #require(table.cellForRow(at: send))
      #expect(cell.accessibilityLabel == "Send message")
      #expect(cell.accessibilityValue == "⌘Return")
      #expect(cell.isAccessibilityElement && cell.accessibilityTraits.contains(.staticText))
      let visible = Set(table.visibleCells.map(ObjectIdentifier.init))
      let last = groups.count - 1
      table.scrollToRow(
        at: IndexPath(row: groups[last].rows.count - 1, section: last), at: .bottom, animated: false
      )
      await screen.settle()
      #expect(
        table.footerView(forSection: last)?.textLabel?.text
          == "With a touch keyboard, Return inserts a new line.")
      table.scrollToRow(at: send, at: .top, animated: false)
      await screen.settle()
      #expect(!visible.isDisjoint(with: table.visibleCells.map(ObjectIdentifier.init)))
      host.rootView = KeyboardShortcutsSheet(nestedAgents: true, terminalSplit: true)
      await screen.settle()
      #expect(table.numberOfRows(inSection: general) == groups[general].rows.count + 1)
      #expect(screen.views(UITableView.self).contains { $0 === table })
      let pane = try #require(groups.firstIndex { $0.id == "Panes" })
      let heading = controller.tableView(table, titleForHeaderInSection: pane)
      #expect(
        heading == (regular ? "Panes · in split view and split terminals" : "Panes · in split view")
      )
    }

    @Test("Accessibility-sized key combinations stack under their labels")
    func largeType() async throws {
      let screen = try InProcessWindow(KeyboardShortcutsSheet(), width: 320, height: 640)
      defer { screen.close() }
      await screen.settle()
      let table = try #require(
        screen.views(UITableView.self).first { $0.accessibilityIdentifier == "keyboard-shortcuts" })
      let path = IndexPath(row: 0, section: 0)
      let initial = try #require(
        table.cellForRow(at: path)?.contentConfiguration as? UIListContentConfiguration)
      let height = table.rectForRow(at: path).height
      screen.window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
      await screen.settle()
      let cell = try #require(table.cellForRow(at: path))
      let large = try #require(cell.contentConfiguration as? UIListContentConfiguration)
      #expect(initial.prefersSideBySideTextAndSecondaryText)
      #expect(!large.prefersSideBySideTextAndSecondaryText)
      #expect(
        large.secondaryTextProperties.font.pointSize
          > initial.secondaryTextProperties.font.pointSize)
      #expect(table.rectForRow(at: path).height > height)
      #expect(cell.accessibilityLabel == "Start a new session" && cell.accessibilityValue == "⌘N")
    }
  }
#endif
