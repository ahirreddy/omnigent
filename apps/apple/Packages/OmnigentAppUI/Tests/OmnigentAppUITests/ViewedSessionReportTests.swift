import AppKit
import Foundation
import Observation
import OmnigentPlatform
import OmnigentTestSupport
import OmnigentUIComponents
import OmnigentViewTesting
import Testing

@testable import OmnigentAppUI
@testable import OmnigentStores

/// What the window tells the core about the chat on screen, which a part of it reads.
@MainActor
@Suite("Viewed session report", .serialized, .timeLimit(.minutes(1)))
struct ViewedSessionReportTests {
  @Observable
  final class WindowFocus {
    var isFocused = true
    var unrelated = 0
  }

  struct Report: Equatable {
    let sessionID: String?
    let isFocused: Bool
  }

  final class Reports {
    var all: [Report] = []
  }

  @Test("Each change of the chat on screen, or of the window's focus, is reported once")
  func reportsEachChange() async throws {
    let tabs = SessionTabGroups()
    tabs.show(.session("a"))
    let chat = try #require(tabs.selected)
    let focus = WindowFocus()
    let reports = Reports()
    let window = NativeObservation()
    let viewer = ViewedSessionReport()
    defer {
      window.cancel()
      viewer.stop()
    }
    window.observe {
      _ = focus.unrelated
      viewer.update(tabs: tabs, focused: focus.isFocused, initial: false) {
        reports.all.append(Report(sessionID: $0, isFocused: $1))
      }
    }
    #expect(reports.all.isEmpty, "the window reports what it opens on itself")

    /// What `change` made the window report.
    func reported(_ change: () -> Void) async -> [Report] {
      reports.all = []
      change()
      await Task.yield()
      return reports.all
    }
    let shell = await reported { tabs.open(.terminal(sessionID: "a", terminalID: "t")) }
    #expect(shell == [Report(sessionID: nil, isFocused: true)], "a terminal is no chat")
    let secondShell = await reported { tabs.open(.terminal(sessionID: "a", terminalID: "u")) }
    #expect(secondShell.isEmpty, "still no chat on screen")
    #expect(
      await reported { focus.unrelated += 1 }.isEmpty, "the window rendered for something else")
    let back = await reported { tabs.current?.select(chat.id) }
    #expect(back == [Report(sessionID: "a", isFocused: true)])
    let switched = await reported { tabs.show(.session("b")) }
    #expect(switched == [Report(sessionID: "b", isFocused: true)])
    let unfocused = await reported { focus.isFocused = false }
    #expect(unfocused == [Report(sessionID: "b", isFocused: false)])
    let inbox = await reported { tabs.show(.inbox) }
    #expect(inbox == [Report(sessionID: nil, isFocused: false)], "a page without a chat")
  }

  @Observable final class Pages {
    var selected: SidebarDestination? = .session("a")
    @ObservationIgnored var all: [SidebarDestination?] = []
  }

  private func observeNavigation(
    _ tabs: SessionTabGroups, _ pages: Pages, focus: WindowFocus
  ) -> NativeObservation {
    let navigation = WindowPageNavigation()
    let selection = NativeValue(get: { pages.selected }, set: { pages.selected = $0 })
    let window = NativeObservation()
    window.observe {
      _ = focus.unrelated
      navigation.update(selection: selection, tabs: tabs) { pages.all.append(tabs.page) }
    }
    return window
  }

  @Test("A page the model changes is handed over once; the window's other renders hand nothing")
  func handsOverEachPage() async {
    let tabs = SessionTabGroups()
    tabs.show(.session("a"))
    let focus = WindowFocus()
    let pages = Pages()
    let window = observeNavigation(tabs, pages, focus: focus)
    defer { window.cancel() }
    #expect(pages.all.isEmpty, "the page the window opened on is the host's already")

    /// The pages `change` handed over.
    func handed(_ change: () -> Void) async -> [SidebarDestination?] {
      pages.all = []
      change()
      await Task.yield()
      await Task.yield()
      #expect(pages.selected == tabs.page)
      return pages.all
    }
    let opened = await handed { tabs.open(.terminal(sessionID: "b", terminalID: "t")) }
    #expect(opened == [.session("b")], "a tab opened in another session shows that session")
    let chat = tabs.current?.tabs.first?.id ?? ""
    let selected = await handed { tabs.current?.select(chat) }
    #expect(selected.isEmpty, "a tab of the same session")
    let unrelated = await handed { focus.unrelated += 1 }
    #expect(unrelated.isEmpty, "the window rendered for something else")
    let removed = await handed { tabs.removeSessions(["b"]) }
    #expect(removed == [.session("a")], "the session shown before the removed one")
    let inbox = await handed { tabs.show(.inbox) }
    #expect(inbox == [.inbox])
    let reset = await handed { tabs.reset() }
    #expect(reset == [nil])
  }

  @Test("A sidebar selection and a different tab change in one frame settle on the selection")
  func simultaneousNavigation() async throws {
    let tabs = SessionTabGroups()
    tabs.show(.session("a"))
    let pages = Pages()
    let window = observeNavigation(tabs, pages, focus: WindowFocus())
    defer { window.cancel() }
    pages.selected = .session("b")
    tabs.show(.session("c"))
    try await eventually("the sidebar route") { pages.all == [.session("b")] }
    #expect(pages.selected == .session("b"))
    #expect(tabs.page == pages.selected)
    #expect(pages.all == [.session("b")])

    tabs.goBack()
    try await eventually("the history route") { pages.selected == .session("c") }
    #expect(pages.selected == .session("c"))
    pages.selected = nil
    try await eventually("the cleared route") { pages.all.count == 3 }
    #expect(tabs.page == nil)
    #expect(pages.all == [.session("b"), .session("c"), nil])
  }

  #if DEBUG
    @Test("Coming back to a chat's tab in the mounted window reads its session")
    func tabSwitchReadsTheSession() async throws {
      let window = try await BudgetWindow.open()
      defer { window.screen.close() }
      window.tabs.select(window.sideChatTabID)
      try await pause(window.screen, .milliseconds(200))
      #expect(await window.list.setUnread(BudgetWindow.shown, true), "the mark was saved")
      try await settle(window.screen, until: "the unread mark") {
        window.list.unreadIDs.contains(BudgetWindow.shown)
      }
      try await Task.sleep(for: .milliseconds(200))
      #expect(window.list.unreadIDs.contains(BudgetWindow.shown), "unread while its chat is hidden")

      window.tabs.select(window.chatTabID)
      try await settle(window.screen, until: "the session read once its chat shows") {
        !window.list.unreadIDs.contains(BudgetWindow.shown)
      }
    }
  #endif
}
