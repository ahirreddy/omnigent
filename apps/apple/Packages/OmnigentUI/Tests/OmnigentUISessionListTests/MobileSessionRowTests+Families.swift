#if os(iOS)
  import Observation
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing
  import UIKit

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  extension MobileSessionRowTests {
    @Test(
      "A family disclosure operates separately from its accessible session", arguments: [393, 1024])
    func discloseFamily(width: Int) async throws {
      let live = FamilySidebar()
      let window = try InProcessWindow(
        view: SidebarHarness { live.sidebar },
        width: CGFloat(width), horizontalSizeClass: width == 393 ? .compact : .regular)
      defer { window.close() }
      await window.settle()

      let toggle = "session-family-toggle-coord"
      let button = try #require(
        window.views(UIButton.self).first { $0.accessibilityIdentifier == toggle })
      #expect(window.shows("session-row-coord"))
      #expect(window.shows("session-row-impl"))
      #expect(window.views(MobileSessionFaceView.self).count >= 2)
      #expect(try window.value(of: toggle) == "Expanded")
      try await window.activate(toggle)
      #expect(
        live.model.state.collapsedFamilies == [
          SidebarFamilyScope.section("Sessions").key(family: "coord")
        ])
      #expect(live.model.selection == .session("solo"))
      #expect(window.shows("session-row-coord"))
      let list = try #require(
        window.views(UITableView.self).first { $0.delegate is MobileAllSessionsController })
      let sessions = list.numberOfSections - 1
      #expect(list.numberOfRows(inSection: sessions) == 2)
      #expect(!window.shows("session-row-impl"))
      #expect(try window.value(of: toggle) == "Collapsed")
      button.sendActions(for: .primaryActionTriggered)
      await window.settle()
      #expect(list.numberOfRows(inSection: sessions) > 2)
      #expect(live.model.state.collapsedFamilies.isEmpty)
      #expect(live.model.selection == .session("solo"))
      #expect(window.shows("session-row-impl"))

      try await window.activate(toggle)
      live.model.state.display.groupBy = .status
      live.model.state.list.unreadIds = ["impl"]
      await window.settle()
      #expect(try window.value(of: toggle) == "Collapsed")
      live.model.state.list.unreadIds = []
      await window.settle()
      #expect(!window.shows("session-row-impl"))
      #expect(try window.value(of: toggle) == "Collapsed")
      try await window.activate(toggle)
      #expect(window.shows("session-row-impl"))
    }

    private struct FamilySidebar {
      let model = FamilyState()

      var sidebar: SidebarView {
        var actions = SidebarActions(sessions: .init())
        actions.setFamilyCollapsed = { key, collapsed in
          if collapsed {
            model.state.collapsedFamilies.insert(key)
          } else {
            model.state.collapsedFamilies.remove(key)
          }
        }
        return SidebarView(
          state: model.state,
          selection: NativeValue(get: { model.selection }, set: { model.selection = $0 }),
          searchText: .constant(""), actions: actions)
      }
    }

    @MainActor @Observable final class FamilyState {
      var state = FamilyFixture.state()
      var selection: SidebarDestination? = .session("solo")
    }

    @Test("Nested branches follow the title, mirror in RTL, and clear when a row is reused")
    func reuseBranch() throws {
      var info = SessionRowInfo()
      info.goal = .init(objective: "Run the checks", status: "active")
      var row = makeRow(session, info: info)
      var environment = NativeViewContext()
      environment.dynamicTypeSize = .init(.accessibilityLarge)
      let face = MobileSessionFaceView()
      func show(_ family: SessionRowFamily, _ direction: InterfaceDirection) {
        row.family = family
        environment.layoutDirection = direction
        face.show(
          row, labels: row.nativeText(row.visibleDetails), now: now, environment: environment)
        face.bounds.size = CGSize(width: 300, height: face.idealSize.height)
        face.layoutIfNeeded()
      }
      show(.standalone, .leftToRight)
      let ordinaryWidth = face.idealSize.width
      show(.nested(continues: false), .leftToRight)
      let layer = try #require(face.layer.sublayers?.compactMap { $0 as? CAShapeLayer }.first)
      let last = try #require(layer.path?.boundingBoxOfPath)
      let rowHeight = max(44, environment.font(.body).lineHeight + 18)
      let beyond = max(0, (rowHeight - face.bounds.height) / 2)
      #expect(abs(last.minY + beyond) < 0.1)
      #expect(abs(last.maxY - face.title.convert(face.title.bounds, to: face).midY) < 0.1)
      #expect(abs(last.minX - SessionFamilyMetrics.connectorX) < 0.1)
      #expect(
        abs(
          face.idealSize.width - ordinaryWidth - SessionFamilyMetrics.step
            - SessionFamilyMetrics.lead) < 0.1)
      show(.nested(continues: true), .rightToLeft)
      let next = try #require(layer.path?.boundingBoxOfPath)
      #expect(abs(next.maxX - (face.bounds.width - last.minX)) < 0.1)
      #expect(abs(next.maxY - face.bounds.height - beyond) < 0.1)
      show(.head(isExpanded: true, toggle: {}), .rightToLeft)
      #expect(layer.isHidden)
      #expect(face.idealSize.width == ordinaryWidth)
    }

  }

#endif
