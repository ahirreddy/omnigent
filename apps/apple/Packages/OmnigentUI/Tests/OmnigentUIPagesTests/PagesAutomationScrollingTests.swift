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
    state.rows[121].lastRunFailed = true
    state.rows[122].isTrigger = true
    state.rows[122].isPaused = true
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
  #if os(macOS)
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
  #else
    @Test(
      "iPhone and iPad keep scroll position, row actions and accessible identifiers after reuse",
      arguments: [393, 1_024])
    func recycledTouchCards(width: Int) async throws {
      let fixture = AutomationScrollFixture()
      let screen = try InProcessWindow(
        AutomationScrollPage(fixture: fixture)
          .environment(\.layoutDirection, width < 600 ? .leftToRight : .rightToLeft),
        width: CGFloat(width), height: 800, horizontalSizeClass: width < 600 ? .compact : .regular)
      defer { screen.close() }
      await screen.settle()
      let region = try #require(screen.views(AutomationCards.self).first)
      let scroll = try #require(
        screen.views(UIScrollView.self).first {
          region.isDescendant(of: $0) && $0.contentSize.height > region.bounds.height
        })
      try await screen.activate("automations-new")
      #expect(fixture.operations == ["new"])
      let pitch = (region.bounds.height + Theme.Spacing.small) / CGFloat(fixture.state.rows.count)
      let firstJump = scroll.convert(CGPoint(x: 0, y: 70 * pitch), from: region)
      scroll.setContentOffset(firstJump, animated: false)
      await screen.settle()
      let original = Set(
        region.subviews.compactMap { $0 as? AutomationTouchCard }.map(ObjectIdentifier.init))
      let top = scroll.convert(CGPoint(x: 0, y: 119 * pitch), from: region)
      scroll.setContentOffset(CGPoint(x: 0, y: top.y), animated: false)
      await screen.settle()
      #expect(region.subviews.count < 24)
      #expect(
        !original.isDisjoint(
          with: region.subviews.compactMap { $0 as? AutomationTouchCard }.map(ObjectIdentifier.init)
        ))
      try await screen.activate("automation-job-121")
      #expect(fixture.operations.last == "open job-121")
      try verifyTouchMenu(screen, width: width, fixture: fixture)
      #expect(screen.shows("automation-schedule-job-123"))
      #expect(
        screen.shows("automation-failed-job-121") && screen.shows("automation-paused-job-122"))
      #expect(!screen.shows("automation-failed-job-120"))
      #expect(try screen.isEnabled("automation-menu-job-121"))
      #expect(try !screen.isEnabled("automation-menu-job-124"))
      let offset = scroll.contentOffset
      fixture.state.rows[121].isBusy = true
      await screen.settle()
      #expect(try !screen.isEnabled("automation-menu-job-121"))
      #expect(scroll.contentOffset == offset)
    }
    private func verifyTouchMenu(
      _ screen: InProcessWindow, width: Int, fixture: AutomationScrollFixture
    ) throws {
      func menu(_ index: Int) throws -> UIButton {
        try #require(
          screen.views(UIButton.self).first {
            $0.accessibilityIdentifier == "automation-menu-job-\(index)"
          })
      }
      let button = try menu(121)
      let cell = try #require(button.superview as? AutomationTouchCard)
      #expect(
        button.bounds.height >= Theme.Control.target && button.bounds.width >= Theme.Control.target)
      #expect((button.frame.midX > cell.bounds.midX) == (width < 600))
      let hit = cell.hitTest(button.center, with: nil)
      #expect(hit === button || hit?.isDescendant(of: button) == true)
      let standard = UITraitCollection(preferredContentSizeCategory: .large)
      let larger = UITraitCollection(preferredContentSizeCategory: .accessibilityExtraExtraLarge)
      let systemScalesText =
        UIFont.preferredFont(forTextStyle: .headline, compatibleWith: larger).lineHeight
        > UIFont.preferredFont(forTextStyle: .headline, compatibleWith: standard).lineHeight
      #expect(
        (AutomationTouchCard.height(for: larger) > AutomationTouchCard.height(for: standard))
          == systemScalesText)
      let run = try #require(
        button.menu?.children.compactMap { $0 as? UIAction }.first { $0.title == "Run now" })
      button.sendAction(run)
      #expect(fixture.operations.last == "run job-121")
      #expect(try menu(122).menu?.children.contains { $0.title == "Run now" } == false)
      let shared = try #require(
        menu(123).menu?.children.compactMap { $0 as? UIAction }.first { $0.title == "Edit" })
      #expect(shared.attributes.contains(.disabled) && shared.subtitle == OwnerOnlyReason.edit)
      #expect(try menu(124).menu == nil)
    }
  #endif
}

#if os(macOS)
  import AppKit
  @testable import OmnigentUITestSupport
#else
  import UIKit
#endif
