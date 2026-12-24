import Foundation
import OSLog
import OmnigentAppUI
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentUIComponents
import OmnigentViewTesting
import OmnigentViewTextReading
import Testing

@testable import OmnigentAppBrowser
@testable import OmnigentBrowser
@testable import OmnigentStores

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

@MainActor struct BrowserTabHostTests {
  struct Fixture {
    let env: BrowserEnvironment
    let host: BrowserTabHost
    let suite = "BrowserTabHostTests.\(UUID().uuidString)"
    init() throws {
      let defaults = try #require(UserDefaults(suiteName: suite))
      let provider = DefaultBrowserEngineProvider()
      env = BrowserEnvironment(
        directory: nil, provider: provider,
        preferences: BrowserPreferences(defaults: defaults, provider: provider), defaults: defaults)
      host = BrowserTabHost(
        environment: env, agent: nil, logger: Logger(subsystem: "tests", category: "tabs"))
    }
    func window(session: String = "s") -> (id: UUID, groups: SessionTabGroups, tabs: TabStore) {
      let groups = SessionTabGroups()
      let host = host
      groups.willClose = { tab in
        guard case .browser(let id) = tab.content else { return tab }
        var closed = tab
        do { closed.browserState = try host.close(id) } catch { Issue.record("close: \(error)") }
        return closed
      }
      let winID = UUID()
      host.attach(window: winID, tabs: groups)
      groups.show(.session(session))
      return (winID, groups, groups.group(session))
    }
    func open(_ path: String, in tabs: TabStore, select: Bool = true) -> (id: UUID, tab: AppTab) {
      let page = host.makePage(url: URL(string: "https://example.com/\(path)"))
      return (
        page.id, tabs.open(.browser(browserID: page.id), select: select, browserState: page.state)
      )
    }
    func removeDefaults() { UserDefaults().removePersistentDomain(forName: suite) }
  }
  private func url(_ path: String) -> URL? { URL(string: "https://example.com/\(path)") }
  private func waitFor(_ cond: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(5)
    while !cond() {
      if ContinuousClock.now >= deadline {
        Issue.record("condition never held")
        return
      }
      try await Task.sleep(for: .milliseconds(10))
    }
  }

  @Test func closedTabsLinksRestoreAndWindowLifecycle() throws {
    let fix = try Fixture()
    defer { fix.removeDefaults() }
    let host = fix.host
    let tabs = fix.window().tabs
    let (pageID, tab) = fix.open("docs", in: tabs)
    tabs.close(tab.id)
    #expect(tabs.closed.map(\.id) == [tab.id] && tabs.closed.first?.browserState != nil)
    #expect(fix.env.recentlyClosed.states.isEmpty)
    let reopened = try #require(tabs.reopenClosed())
    _ = host.content(for: pageID, restoring: reopened.browserState, navigation: nil) {}
    #expect(reopened.content == .browser(browserID: pageID) && tabs.closed.isEmpty)
    #expect(host.status(of: pageID)?.url?.host() == "example.com")
    tabs.close(reopened.id)
    #expect(tabs.closed.count == 1 && fix.env.recentlyClosed.states.isEmpty)
    #expect(fix.env.reopenClosedTab() == nil)
    let linkURL = try #require(url("?review=1#notes"))
    let linkPage = host.makePage(url: linkURL)
    let model = try #require(host.page(linkPage.id))
    #expect(!model.isActivated && host.reusableLinkURL(of: linkPage.id) == linkURL)
    model.setAgentControl(.idle)
    #expect(host.reusableLinkURL(of: linkPage.id) == nil)
    model.setAgentControl(nil)
    let profiles = fix.env.profiles
    let origProfile = profiles.defaultProfileID
    try profiles.setDefault(try profiles.create(name: "Work", color: .green).id)
    #expect(host.reusableLinkURL(of: linkPage.id) == nil)
    try profiles.setDefault(origProfile)
    #expect(host.reusableLinkURL(of: linkPage.id) == linkURL)
    _ = try host.close(linkPage.id)
    #expect(host.reusableLinkURL(of: linkPage.id) == nil)
    let orig = host.makePage(url: nil)
    let assigned = UUID()
    let copy = try host.restore(assigned, from: orig.state)
    #expect(copy.id == assigned && copy.snapshotForRestore().id != orig.id)
    _ = try host.close(assigned)
    #expect(host.page(orig.id)?.id == orig.id)
    let (first, second) = (fix.window(session: "one").tabs, fix.window(session: "two").tabs)
    let basePage = host.makePage(url: url("a"))
    let openerTab = second.open(
      .browser(browserID: basePage.id), browserState: basePage.state, browserLinkSessionID: "child")
    second.open(.newTab)
    let opener = try #require(host.page(basePage.id))
    let popup = fix.env.openTab(url: url("b"), profileID: opener.profileID, opener: opener)
    let adopted = try #require(second.selected)
    #expect(first.tabs.count == 1 && adopted.content == .browser(browserID: popup.id))
    #expect(adopted.browserState != nil && adopted.browserLinkSessionID == "child")
    #expect(host.status(of: popup.id)?.url?.path() == "/b")
    second.select(openerTab.id)
    let bgTab = fix.env.openTab(
      url: url("c"), profileID: opener.profileID, opener: opener, disposition: .backgroundTab)
    let bgItem = second.tabs.first { $0.content == .browser(browserID: bgTab.id) }
    #expect(second.selectedID == openerTab.id && bgItem?.browserLinkSessionID == "child")
    second.open(.newTab)
    fix.env.onSwitchToTab?(opener.id)
    #expect(second.selectedID == openerTab.id)
    fix.env.onCloseTab?(opener)
    #expect(!second.tabs.contains { $0.id == openerTab.id } && host.page(basePage.id) == nil)
    let closeWin = fix.window()
    let closeID = fix.open("a", in: closeWin.tabs).id
    #expect(host.isPageShown(closeID, outside: UUID()))
    #expect(!host.isPageShown(closeID, outside: closeWin.id))
    host.windowClosed(closeWin.id)
    #expect(host.page(closeID) == nil && fix.env.recentlyClosed.states.isEmpty)
    let detWin = fix.window()
    let detID = fix.open("a", in: detWin.tabs).id
    #expect(host.isPageShown(detID, outside: UUID()))
    host.detach(window: detWin.id)
    #expect(!host.isPageShown(detID, outside: UUID()) && host.page(detID) != nil)
    host.windowClosed(detWin.id)
    #expect(host.page(detID) != nil)
  }

  @Test func designRequestsAndDevToolsAgentControl() async throws {
    let fix = try Fixture()
    defer { fix.removeDefaults() }
    let host = fix.host
    let win = fix.window(session: "conv_a")
    var delivered: [DesignOutboxRequest] = []
    let outbox = DesignRequestOutbox(
      timing: .init(poll: .milliseconds(5), turnStart: .milliseconds(10)),
      isRunning: { _ in false },
      owner: { DesignOutboxOwner(server: "https://agents.example.com", account: "ada") },
      deliver: { delivered.append($0) })
    host.attachDesignRequests(window: win.id, outbox: outbox)
    let page = host.makePage(url: URL(string: "https://app.example.test/a?secret=1"))
    win.tabs.open(.browser(browserID: page.id), browserState: page.state)
    let model = try #require(host.page(page.id))
    let elem = BrowserDesignElement(tag: "h1", text: "Welcome")
    let req = BrowserDesignRequest(
      content: .element(elem, request: "Bigger"), pageURL: model.url, screenshotPNG: Data([1]))
    try host.queueDesignRequest(req, from: model)
    try await waitFor { !delivered.isEmpty }
    let sent = try #require(delivered.first)
    #expect(fix.env.designRequestSender != nil && sent.sessionID == "conv_a")
    #expect(sent.tool == .annotate && sent.label == "Annotate h1 \"Welcome\"")
    #expect(sent.files.map(\.name) == ["design-element.png"])
    #expect(sent.text.hasPrefix("Bigger\n\n---\n[Design Mode \u{2014} modify this element"))
    try await waitFor { model.designTools.notice?.message == DesignRequestOutbox.Copy.sent }
    let draw = BrowserDesignRequest(
      content: .drawing(note: "", marks: 2), pageURL: model.url, screenshotPNG: Data([2]))
    let unshot = BrowserDesignRequest(
      content: .element(elem, request: "Bigger"), pageURL: nil, screenshotPNG: nil)
    #expect(DesignRequestMessage.text(draw).contains("Page: https://app.example.test\n"))
    #expect(DesignRequestMessage.files(draw).first?.name == "design-drawing.png")
    #expect(DesignRequestMessage.text(unshot).contains(DesignToolPrompt.noScreenshotLine))
    #expect(DesignRequestMessage.files(unshot).isEmpty)
    let devWin = fix.window()
    let (agentID, agentTab) = fix.open("inbox", in: devWin.tabs, select: false)
    _ = host.content(for: agentID, restoring: agentTab.browserState, navigation: nil) {}
    host.devToolsTargets[agentID] = "TARGET-1"
    var stops = 0
    func setAgent(_ state: String, stop: @escaping @MainActor () -> Void = {}) throws {
      try host.setDevToolsAgentState(
        sessionID: "s", targetID: "TARGET-1", state: state, stopTurn: stop)
    }
    try setAgent("active") { stops += 1 }
    let agentOwners = await host.devToolsTabs(sessionID: "s").map(\.owner)
    #expect(host.status(of: agentID)?.agentControl == .active && agentOwners == ["agent"])
    let agentModel = try #require(host.page(agentID))
    agentModel.performAgentControl(.takeOver)
    try setAgent("active") { stops += 1 }
    let userOwners = await host.devToolsTabs(sessionID: "s").map(\.owner)
    #expect(host.status(of: agentID)?.agentControl == .user && userOwners == ["user"])
    agentModel.performAgentControl(.handBack)
    #expect(agentModel.agentControl == .idle)
    agentModel.performAgentControl(.stop)
    #expect(agentModel.agentControl == .user && stops == 1)
    try setAgent("released")
    #expect(host.status(of: agentID)?.agentControl == nil)
    devWin.groups.liveLimit = 1
    devWin.groups.show(.session("other"))
    #expect(!devWin.groups.liveSessionIDs.contains("s"))
    try setAgent("idle")
    #expect(devWin.groups.liveSessionIDs.contains("s"))
    try setAgent("released")
    #expect(!devWin.groups.liveSessionIDs.contains("s"))
  }
}

#if os(macOS)
  extension BrowserTabHostTests {
    @Test func focusedKeyboardAndPaneCommands() async throws {
      let fix = try Fixture()
      defer { fix.removeDefaults() }
      let host = fix.host
      let page = host.makePage(url: URL(string: "data:text/html,page"))
      let model = try #require(host.page(page.id))
      let single = OffscreenWindow(
        host.content(for: page.id, restoring: page.state, navigation: nil) {}, width: 700,
        height: 500)
      defer { single.close() }
      let deadline = ContinuousClock.now + .seconds(3)
      var focused = false
      while !focused, ContinuousClock.now < deadline {
        single.settle(0.005)
        try await Task.sleep(for: .milliseconds(5))
        if let kbView = model.tab?.keyboardView, let resp = single.window.firstResponder as? NSView
        {
          focused = resp.isDescendant(of: kbView)
        }
      }
      #expect(focused)
      let pages = [host.makePage(url: nil), host.makePage(url: nil)]
      let first = try #require(host.models[pages[0].id])
      let second = try #require(host.models[pages[1].id])
      var cmds = NativeViewContext()
      let row = NativeStack(.horizontal)
      let views = pages.map { host.content(for: $0.id, restoring: $0.state, navigation: nil) {} }
      for view in views { row.append(view, share: 1) }
      let screen = OffscreenWindow(row, width: 1000, height: 450)
      defer { screen.close() }
      func select(_ pane: Int, hidden: Int? = nil) {
        for idx in views.indices {
          var ctx = NativeViewContext()
          ctx.isActiveTabPane = pane == idx
          ctx.isTabContentHidden = hidden == idx
          ctx.workspaceCommands = { if let active = $0 { cmds = active } }
          host.update(views[idx], in: ctx)
        }
      }
      select(0)
      #expect(await screen.waitUntil { cmds.activeBrowserTab?.model === first })
      let firstPage = try #require(first.tab)
      let secondPage = try #require(second.tab)
      select(1)
      let active = try #require(cmds.activeBrowserTab)
      active.model.toggleMute()
      #expect(active.model === second && second.isMuted && !first.isMuted)
      select(2)
      #expect(cmds.activeBrowserTab == nil)
      select(0, hidden: 0)
      #expect(cmds.activeBrowserTab == nil)
      select(0)
      #expect(cmds.activeBrowserTab?.model === first)
      #expect(first.tab === firstPage && second.tab === secondPage)
    }
  }
#endif
