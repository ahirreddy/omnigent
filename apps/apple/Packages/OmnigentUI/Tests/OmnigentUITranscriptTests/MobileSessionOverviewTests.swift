#if os(iOS)
  import OmnigentViewTesting
  import SwiftUI
  import Testing
  import UIKit
  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @MainActor @Suite("Mobile session overview", .serialized)
  struct MobileSessionOverviewTests {
    @Test("Wide chat chrome docks the native cost table and hides it from the shared header")
    func dockedChat() async throws {
      let suite = "session-overview-\(UUID().uuidString)"
      let defaults = try #require(UserDefaults(suiteName: suite))
      defer { defaults.removePersistentDomain(forName: suite) }
      let chrome = SessionChrome(
        state: PreviewData.conversation, extras: ConversationExtras(),
        actions: ConversationActions(), mode: .constant(.chat), showsInspector: .constant(false),
        inspectorTab: .constant(.files), fork: .constant(nil))
      let content = Text("Conversation").frame(maxWidth: .infinity, maxHeight: .infinity)
        .sessionChrome(chrome).modifier(SessionOverviewWindowWidth())
        .environment(\.offersSessionOverview, true).defaultAppStorage(defaults)
      let screen = try InProcessWindow(
        content, width: 1366, height: 620, horizontalSizeClass: .regular)
      defer { screen.close() }
      await screen.settle()
      let table = try #require(
        screen.views(UITableView.self).first {
          $0.cellForRow(at: IndexPath(row: 0, section: 0))?.accessibilityIdentifier
            == "session-overview-cost"
        })
      #expect(abs(table.bounds.width - 256) < 1)
      try await screen.activate("Hide session overview")
      for _ in 0..<20 where table.window != nil { await screen.settle(.milliseconds(50)) }
      #expect(table.window == nil)
      #expect(defaults.string(forKey: "omnigent:session-overview-docked") == "closed")
    }

    @Test("The compact cost chip opens and dismisses the native session overview")
    func popover() async throws {
      var state = PreviewData.conversation
      state.sections = [
        EventSection(
          id: "usage", title: "Usage", summary: "",
          details: [
            DetailSection(id: "overview_cost", title: "Session cost", text: "$12.50")
          ])
      ]
      let screen = try InProcessWindow(
        SessionCostChip(state: state, costs: nil)
          .environment(\.offersSessionOverview, true), width: 393, height: 640,
        horizontalSizeClass: .compact)
      defer { screen.close() }
      try await screen.activate("header-session-cost")
      await screen.settle(.milliseconds(400))
      let table = try #require(screen.views(UITableView.self).first)
      let first = try #require(table.cellForRow(at: IndexPath(row: 0, section: 0)))
      #expect(first.accessibilityLabel == "Session cost" && first.accessibilityValue == "$12.50")
      #expect(
        table.bounds.width > 250
          && table.bounds.height >= table.rectForRow(at: IndexPath(row: 0, section: 0)).height)
      try await screen.activate("Hide session overview")
      for _ in 0..<20 where screen.controller.presentedViewController != nil {
        await screen.settle(.milliseconds(80))
      }
      #expect(!screen.views(UITableView.self).contains { $0 === table })
    }

    @Test("Live costs update the accessible row in place and retain a parked agent after insertion")
    func liveCosts() async throws {
      let agents = (0..<100).map {
        SessionOverviewRow(id: .agent("child-\($0)"), title: "Agent \($0)", value: "~$0.10")
      }
      var rows =
        [
          SessionOverviewRow(id: .cost, title: "Session cost", value: "$12"),
          SessionOverviewRow(id: .agents, title: "Sub-agents"),
        ] + agents
      let host = UIHostingController(rootView: MobileSessionOverviewTable(rows: rows))
      let screen = try InProcessWindow(controller: host, width: 300, height: 360)
      defer { screen.close() }
      await screen.settle()
      let table = try #require(screen.views(UITableView.self).first)
      let target = IndexPath(row: 60, section: 1)
      let top = table.rectForRow(at: target).minY + 3
      table.setContentOffset(CGPoint(x: 0, y: top), animated: false)
      await screen.settle()
      let cell = try #require(table.cellForRow(at: target))
      #expect(table.delegate?.tableView?(table, canFocusRowAt: target) == true)
      let preferred = try #require(
        table.delegate?.indexPathForPreferredFocusedView?(in: table))
      #expect(table.indexPathsForVisibleRows?.contains(preferred) == true)
      #expect(
        cell.accessibilityIdentifier == "subagent-cost" && cell.accessibilityLabel == "Agent 60")
      #expect(cell.accessibilityValue == "Estimated cost ~$0.10")
      let parked = table.contentOffset.y
      rows[62].value = "$0.28"
      host.rootView = MobileSessionOverviewTable(rows: rows)
      await screen.settle()
      #expect(table.cellForRow(at: target) === cell && cell.accessibilityValue == "Cost $0.28")
      #expect(abs(table.contentOffset.y - parked) < 1)
      rows.insert(.init(id: .model("example"), title: "Example model", value: "$0.15"), at: 1)
      host.rootView = MobileSessionOverviewTable(rows: rows)
      await screen.settle()
      #expect(abs(table.rectForRow(at: target).minY + 3 - table.contentOffset.y) < 2)
      #expect(table.cellForRow(at: target)?.accessibilityValue == "Cost $0.28")
    }

    @Test("Large type preserves readable amounts, line counts and the failure footer")
    func readable() async throws {
      let rows = [
        SessionOverviewRow(id: .cost, title: "Session cost", value: "$12"),
        SessionOverviewRow(id: .lines, title: "Lines", value: "+18", removed: "−7"),
        SessionOverviewRow(id: .agents, title: "Sub-agents"),
        SessionOverviewRow(id: .agent("a"), title: "Agent with a longer descriptive name"),
        SessionOverviewRow(id: .failure, title: "Costs unavailable: Offline"),
      ]
      let screen = try InProcessWindow(
        MobileSessionOverviewTable(rows: rows)
          .environment(\.dynamicTypeSize, .accessibility3), width: 280, height: 540)
      defer { screen.close() }
      await screen.settle()
      let table = try #require(screen.views(UITableView.self).first)
      let cell = try #require(table.cellForRow(at: IndexPath(row: 1, section: 0)))
      #expect(
        cell.isAccessibilityElement && cell.accessibilityIdentifier == "session-overview-lines")
      #expect(cell.accessibilityLabel == "Lines" && cell.accessibilityValue == "+18, −7")
      let config = try #require(cell.contentConfiguration as? UIListContentConfiguration)
      #expect(!config.prefersSideBySideTextAndSecondaryText)
      #expect(
        config.textProperties.font.pointSize > 30
          && config.secondaryTextProperties.font.pointSize > 30)
      #expect(table.rectForRow(at: IndexPath(row: 1, section: 0)).height > 44)
      #expect(
        table.dataSource?.tableView?(table, titleForFooterInSection: 1)
          == "Costs unavailable: Offline")
    }
  }
#endif
