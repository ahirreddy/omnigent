#if os(macOS)
  import OmnigentViewTesting
  import SwiftUI
  import Testing

  @testable import OmnigentUIComponents

  @MainActor @Observable private final class AutomationScrollFixture {
    var state: AutomationsViewState
    var operations: [String] = []

    init() {
      let rows = (0..<240).map { index in
        AutomationRow(
          id: "job-\(index)", name: "Task \(index)", scheduleText: "Every morning",
          isPaused: false)
      }
      state = AutomationsViewState(rows: rows, hasAny: true)
      state.rows[122].isTrigger = true
      state.rows[123].sharedBy = "Taylor"
      state.rows[124].isBusy = true
    }

    var page: some View {
      var actions = AutomationsActions()
      actions.create = { self.operations.append("new") }
      actions.openDetail = { self.operations.append("open \($0)") }
      actions.runNow = { self.operations.append("run \($0)") }
      actions.edit = { self.operations.append("edit \($0)") }
      return AutomationsView(state: state, actions: actions)
    }
  }

  private struct AutomationScrollPage: View {
    let fixture: AutomationScrollFixture
    var body: some View { fixture.page }
  }

  @MainActor @Suite("Automations scrolling", .serialized)
  struct PagesAutomationScrollingTests {
    @Test("Resizing across a screenful keeps the short list and its active search editor")
    func resizeShortList() throws {
      let fixture = AutomationScrollFixture()
      fixture.state.rows = Array(fixture.state.rows.prefix(10))
      let screen = OffscreenWindow(
        AutomationScrollPage(fixture: fixture), width: 1_000, height: 1_000)
      defer { screen.close() }
      let field = try #require(screen.allViews.compactMap { $0 as? NSSearchField }.first)
      let firstMenu = try #require(screen.popUps.first)
      field.selectText(nil)
      let editor = try #require(screen.window.firstResponder)
      screen.window.setContentSize(CGSize(width: 620, height: 530))
      screen.settle()
      #expect(screen.allViews.contains { $0 === field })
      #expect(screen.window.firstResponder === editor)
      #expect(screen.popUps.contains { $0 === firstMenu })
      #expect(!screen.allViews.contains { $0 is AutomationCards })
    }

    @Test("Reused Mac cards perform the current action and keep owner, trigger and busy rules")
    func recycledMacMenus() throws {
      let fixture = AutomationScrollFixture()
      let screen = OffscreenWindow(
        AutomationScrollPage(fixture: fixture), width: 1_000, height: 800)
      defer { screen.close() }
      let region = try #require(screen.allViews.compactMap { $0 as? AutomationCards }.first)
      let scroll = try #require(region.enclosingScrollView)
      let pitch = (region.bounds.height + Theme.Spacing.small) / CGFloat(fixture.state.rows.count)
      let document = try #require(scroll.documentView)
      let firstJump = document.convert(CGPoint(x: 0, y: 70 * pitch), from: region)
      scroll.contentView.scroll(to: firstJump)
      scroll.reflectScrolledClipView(scroll.contentView)
      screen.settle()
      let original = Set(region.subviews.map(ObjectIdentifier.init))
      let top = document.convert(CGPoint(x: 0, y: 119 * pitch), from: region)
      scroll.contentView.scroll(to: CGPoint(x: 0, y: top.y))
      scroll.reflectScrolledClipView(scroll.contentView)
      screen.settle()
      #expect(region.subviews.count < 24)
      #expect(!original.isDisjoint(with: region.subviews.map(ObjectIdentifier.init)))

      func menu(_ index: Int) throws -> NSButton {
        let midpoint = (CGFloat(index) + 0.5) * pitch
        let host = try #require(
          region.subviews.first { $0.frame.minY <= midpoint && $0.frame.maxY > midpoint })
        return try #require(screen.popUps.first { $0.isDescendant(of: host) })
      }
      try screen.choose("Run now", inPopUp: try menu(121))
      #expect(fixture.operations == ["run job-121"])
      #expect(try !screen.titles(inPopUp: menu(122)).contains("Run now"))
      try screen.choose("Edit", inPopUp: try menu(123))
      #expect(fixture.operations == ["run job-121"])
      #expect(try !menu(124).isEnabled)
      let offset = scroll.contentView.bounds.origin
      fixture.state.rows[121].isBusy = true
      screen.settle()
      #expect(try !menu(121).isEnabled)
      #expect(scroll.contentView.bounds.origin == offset)
    }
  }

  import AppKit
  @testable import OmnigentUITestSupport
#endif
