#if os(iOS)
  import OmnigentViewTesting
  import Observation
  import OmnigentPlatform
  import Testing
  import UIKit

  @testable import OmnigentUIComponents

  @Suite("Composer sub-agent chooser on iPhone and iPad", .serialized)
  @MainActor
  struct MobileComposerSubagentTests {
    @Observable fileprivate final class Feed {
      var children = (0..<80).map {
        SubagentChild(id: "child-\($0)", title: "Child \($0)", agent: "Research", status: .working)
      }
      var opened: [String] = []
      var enabled = true
    }

    private func trigger(_ feed: Feed, cli: Bool = false) -> UIView {
      ComposerTouchHost { view, context in
        var tray = ComposerTray()
        tray.indicators = ComposerTaskIndicators(subagents: feed.children)
        var actions = ComposerActions(send: {})
        if feed.enabled { actions.extras.indicators.openSubagent = { feed.opened.append($0) } }
        if cli {
          let line = CLIStatusLine(
            state: ComposerViewState(tray: tray), actions: actions, warnings: [],
            showsWarnings: .constant(false))
          if let status = view as? ComposerStatus {
            line.update(status, in: context)
            return status
          }
          return line.makeView(in: context)
        }
        let bar = ComposerTrayView(tray: tray, context: nil, actions: actions.extras)
        if let status = view as? ComposerStatus {
          bar.update(status, in: context)
          return status
        }
        return bar.makeView(in: context)
      }
    }

    @Test("The composer opens the latest child from a reused row and dismisses")
    func liveChooser() async throws {
      let feed = Feed()
      let screen = try InProcessWindow(view: trigger(feed))
      defer { screen.close() }
      try await screen.activate("composer-subagents")
      await screen.settle(.milliseconds(400))
      let table = try #require(screen.views(UITableView.self).first)
      #expect(table.numberOfRows(inSection: 0) == 80)
      #expect(table.visibleCells.count < 20)
      let offscreen = table.rectForRow(at: IndexPath(row: 70, section: 0))
      #expect(table.focusItems(in: offscreen).isEmpty)
      #expect(!table.focusItems(in: table.bounds).isEmpty)
      let path = IndexPath(row: 60, section: 0)
      table.scrollToRow(at: path, at: .middle, animated: false)
      await screen.settle()
      let offset = table.contentOffset.y
      let cell = try #require(table.cellForRow(at: path))
      feed.children[60].goal = "Review changes"
      feed.children[60].status = .needsYou
      feed.children[60].statusLabel = "Awaiting review"
      await screen.settle()
      #expect(table.cellForRow(at: path) === cell)
      #expect(abs(table.contentOffset.y - offset) < 1)
      #expect(cell.accessibilityLabel == "Review changes, Awaiting review")
      #expect(cell.accessibilityHint == "Opens the sub-agent")
      let top = try #require(table.indexPathsForVisibleRows?.min())
      let id = feed.children[top.row].id
      let gap = table.rectForRow(at: top).minY - table.contentOffset.y
      feed.children.insert(SubagentChild(id: "new", title: "New", status: .launching), at: 0)
      await screen.settle()
      let next = try #require(table.indexPathsForVisibleRows?.min())
      #expect(feed.children[next.row].id == id)
      #expect(abs((table.rectForRow(at: next).minY - table.contentOffset.y) - gap) < 1)
      try await screen.activate("composer-subagent-child-60")
      #expect(feed.opened == ["child-60"])
      for _ in 0..<25 where screen.controller.presentedViewController != nil {
        await screen.settle()
      }
      #expect(screen.controller.presentedViewController == nil)
    }

    @Test("Hardware arrows reveal the selection and Return opens the same child after a prepend")
    func keyboardSelection() async throws {
      let feed = Feed()
      let screen = try InProcessWindow(view: trigger(feed, cli: true))
      defer { screen.close() }
      try await screen.activate("composer-subagents")
      await screen.settle(.milliseconds(400))
      let table = try #require(screen.views(UITableView.self).first)
      let controller = try #require(table.delegate as? MobileComposerSubagentList.Controller)
      let down = try #require(
        controller.keyCommands.first { $0.input == UIKeyCommand.inputDownArrow })
      let enter = try #require(controller.keyCommands.first { $0.input == "\r" })
      let move = try #require(down.action)
      let open = try #require(enter.action)
      for _ in 0..<15 {
        #expect(UIApplication.shared.sendAction(move, to: controller, from: down, for: nil))
      }
      let selected = try #require(table.indexPathForSelectedRow)
      #expect(selected.row == 14)
      #expect(table.indexPathsForVisibleRows?.contains(selected) == true)
      let selectedCell = try #require(table.cellForRow(at: selected))
      #expect(selectedCell.backgroundConfiguration?.backgroundColor != nil)
      #expect(selectedCell.accessibilityTraits.contains(.selected))
      feed.children.insert(SubagentChild(id: "new", title: "New", status: .launching), at: 0)
      await screen.settle()
      #expect(table.indexPathForSelectedRow?.row == 15)
      #expect(UIApplication.shared.sendAction(open, to: controller, from: enter, for: nil))
      #expect(feed.opened == ["child-14"])
    }

    @Test("Read-only rows, keyboard activation, accessibility text sizes and repeated tools")
    func keyboardAndAccessibility() async throws {
      let feed = Feed()
      feed.children = [
        SubagentChild(id: "one", title: "Search", agent: "Search", status: .needsYou),
        SubagentChild(id: "two", title: "Index", agent: "Research", status: .failed),
      ]
      feed.enabled = false
      let screen = try InProcessWindow(
        view: trigger(feed, cli: true), width: 940, height: 720, horizontalSizeClass: .regular)
      defer { screen.close() }
      try await screen.activate("composer-subagents")
      await screen.settle(.milliseconds(400))
      let table = try #require(screen.views(UITableView.self).first)
      let first = IndexPath(row: 0, section: 0)
      let last = IndexPath(row: 1, section: 0)
      let cell = try #require(table.cellForRow(at: last))
      #expect(cell.accessibilityTraits.contains(.notEnabled))
      #expect(!cell.accessibilityActivate())
      #expect(table.delegate?.tableView?(table, canFocusRowAt: first) == false)
      #expect(table.rectForRow(at: first).height < table.rectForRow(at: last).height)
      let oldHeight = table.rectForRow(at: last).height
      feed.enabled = true
      screen.window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
      await screen.settle()
      #expect(table.rectForRow(at: last).height > oldHeight)
      #expect(table.delegate?.tableView?(table, canFocusRowAt: last) == true)
      #expect(table.delegate?.tableView?(table, canPerformPrimaryActionForRowAt: last) == true)
      table.delegate?.tableView?(table, performPrimaryActionForRowAt: last)
      #expect(feed.opened == ["two"])
    }
  }
#endif
