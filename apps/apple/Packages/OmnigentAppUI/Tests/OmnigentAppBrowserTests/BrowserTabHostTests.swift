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

private func chk(_ flags: Bool..., sourceLocation: SourceLocation = #_sourceLocation) {
  for ok in flags { #expect(ok, sourceLocation: sourceLocation) }
}
private func req<Val>(_ val: Val?, sourceLocation: SourceLocation = #_sourceLocation) throws -> Val
{ try #require(val, sourceLocation: sourceLocation) }

private struct BrowserWin {
  let id: UUID
  let groups: SessionTabGroups
  let tabs: TabStore
}

struct BrowserTabHostTests {
  struct Fixture {
    let (env, host): (BrowserEnvironment, BrowserTabHost)
    let suite = "BrowserTabHostTests.\(UUID().uuidString)"
    init() throws {
      let (defs, prov) = (try req(UserDefaults(suiteName: suite)), DefaultBrowserEngineProvider())
      env = BrowserEnvironment(
        directory: nil, provider: prov,
        preferences: BrowserPreferences(defaults: defs, provider: prov), defaults: defs)
      host = BrowserTabHost(
        environment: env, agent: nil, logger: Logger(subsystem: "t", category: "t"))
    }
    fileprivate func window(_ sid: String = "s") -> BrowserWin {
      let (groups, host, winID) = (SessionTabGroups(), host, UUID())
      groups.willClose = { tab in
        guard case .browser(let id) = tab.content else { return tab }
        var closed = tab
        do { closed.browserState = try host.close(id) } catch { Issue.record("close: \(error)") }
        return closed
      }
      host.attach(window: winID, tabs: groups)
      groups.show(.session(sid))
      return BrowserWin(id: winID, groups: groups, tabs: groups.group(sid))
    }
    func open(_ path: String, in tabs: TabStore, select: Bool = true) -> (id: UUID, tab: AppTab) {
      let page = host.makePage(url: URL(string: "https://example.com/\(path)"))
      return (
        page.id, tabs.open(.browser(browserID: page.id), select: select, browserState: page.state)
      )
    }
    func content(_ id: UUID, _ state: Data?) -> NativeView {
      host.content(for: id, restoring: state, navigation: nil) {}
    }
    func removeDefaults() { UserDefaults().removePersistentDomain(forName: suite) }
  }
  private func url(_ path: String) -> URL? { URL(string: "https://example.com/\(path)") }
  private func waitFor(_ cond: () -> Bool) async throws {
    let end = ContinuousClock.now + .seconds(5)
    while !cond() {
      if ContinuousClock.now >= end {
        Issue.record("condition never held")
        return
      }
      try await Task.sleep(for: .milliseconds(10))
    }
  }
  @Test func closedTabsLinksRestoreAndWindowLifecycle() throws {
    let fix = try Fixture()
    defer { fix.removeDefaults() }
    let (host, env, tabs) = (fix.host, fix.env, fix.window().tabs)
    let (pageID, tab) = fix.open("docs", in: tabs)
    tabs.close(tab.id)
    let reopened = try req(tabs.reopenClosed())
    _ = fix.content(pageID, reopened.browserState)
    chk(
      reopened.content == .browser(browserID: pageID),
      host.status(of: pageID)?.url?.host() == "example.com", env.recentlyClosed.states.isEmpty,
      env.reopenClosedTab() == nil)
    let linkURL = try req(url("?review=1#notes"))
    let linkID = host.makePage(url: linkURL).id
    let (model, origProf) = try (req(host.page(linkID)), env.profiles.defaultProfileID)
    let workID = try env.profiles.create(name: "Work", color: .green).id
    chk(!model.isActivated, host.reusableLinkURL(of: linkID) == linkURL)
    model.setAgentControl(.idle)
    let agentNil = host.reusableLinkURL(of: linkID) == nil
    model.setAgentControl(nil)
    try env.profiles.setDefault(workID)
    let profNil = host.reusableLinkURL(of: linkID) == nil
    try env.profiles.setDefault(origProf)
    let profRestored = host.reusableLinkURL(of: linkID) == linkURL
    _ = try host.close(linkID)
    let (orig, assigned) = (host.makePage(url: nil), UUID())
    let copy = try host.restore(assigned, from: orig.state)
    let (first, second) = (fix.window("one").tabs, fix.window("two").tabs)
    let basePage = host.makePage(url: url("a"))
    let opt = second.open(
      .browser(browserID: basePage.id), browserState: basePage.state, browserLinkSessionID: "child")
    second.open(.newTab)
    let opener = try req(host.page(basePage.id))
    let popup = env.openTab(url: url("b"), profileID: opener.profileID, opener: opener)
    let got = try req(second.selected)
    second.select(opt.id)
    let bgTab = env.openTab(
      url: url("c"), profileID: opener.profileID, opener: opener, disposition: .backgroundTab)
    second.open(.newTab)
    env.onSwitchToTab?(opener.id)
    _ = try host.close(assigned)
    chk(
      agentNil, profNil, profRestored, host.reusableLinkURL(of: linkID) == nil, copy.id == assigned,
      copy.snapshotForRestore().id != orig.id, host.page(orig.id)?.id == orig.id,
      first.tabs.count == 1, got.content == .browser(browserID: popup.id),
      got.browserLinkSessionID == "child", host.status(of: popup.id)?.url?.path() == "/b",
      second.selectedID == opt.id,
      second.tabs.first { $0.content == .browser(browserID: bgTab.id) }?.browserLinkSessionID
        == "child")
    env.onCloseTab?(opener)
    chk(!second.tabs.contains { $0.id == opt.id }, host.page(basePage.id) == nil)
    for detach in [false, true] {
      let win = fix.window()
      let tid = fix.open("a", in: win.tabs).id
      chk(host.isPageShown(tid, outside: UUID()), !host.isPageShown(tid, outside: win.id))
      if detach { host.detach(window: win.id) }
      host.windowClosed(win.id)
      chk((host.page(tid) != nil) == detach, env.recentlyClosed.states.isEmpty)
    }
  }
  @Test func designRequestsDevToolsAndPaneCommands() async throws {
    let fix = try Fixture()
    defer { fix.removeDefaults() }
    let (host, win) = (fix.host, fix.window("conv_a"))
    var (delivered, stops) = ([DesignOutboxRequest](), 0)
    let outbox = DesignRequestOutbox(
      timing: .init(poll: .milliseconds(5), turnStart: .milliseconds(10)),
      isRunning: { _ in false },
      owner: { DesignOutboxOwner(server: "https://agents.example.com", account: "ada") },
      deliver: { delivered.append($0) })
    host.attachDesignRequests(window: win.id, outbox: outbox)
    let page = host.makePage(url: URL(string: "https://app.example.test/a?secret=1"))
    win.tabs.open(.browser(browserID: page.id), browserState: page.state)
    let (model, elem) = (
      try req(host.page(page.id)), BrowserDesignElement(tag: "h1", text: "Welcome")
    )
    try host.queueDesignRequest(
      BrowserDesignRequest(
        content: .element(elem, request: "Bigger"), pageURL: model.url, screenshotPNG: Data([1])),
      from: model)
    try await waitFor { !delivered.isEmpty }
    let sent = try req(delivered.first)
    try await waitFor { model.designTools.notice?.message == DesignRequestOutbox.Copy.sent }
    let draw = BrowserDesignRequest(
      content: .drawing(note: "", marks: 2), pageURL: model.url, screenshotPNG: Data([2]))
    let unshot = BrowserDesignRequest(
      content: .element(elem, request: "Bigger"), pageURL: nil, screenshotPNG: nil)
    chk(
      fix.env.designRequestSender != nil, sent.sessionID == "conv_a", sent.tool == .annotate,
      sent.files.map(\.name) == ["design-element.png"],
      DesignRequestMessage.text(draw).contains("Page: https://app.example.test\n"),
      DesignRequestMessage.files(draw).first?.name == "design-drawing.png",
      DesignRequestMessage.text(unshot).contains(DesignToolPrompt.noScreenshotLine),
      DesignRequestMessage.files(unshot).isEmpty)
    let devWin = fix.window()
    let (agentID, agentTab) = fix.open("inbox", in: devWin.tabs, select: false)
    _ = fix.content(agentID, agentTab.browserState)
    host.devToolsTargets[agentID] = "TARGET-1"
    func setAgent(_ state: String, stop: @escaping @MainActor () -> Void = {}) throws {
      try host.setDevToolsAgentState(
        sessionID: "s", targetID: "TARGET-1", state: state, stopTurn: stop)
    }
    try setAgent("active") { stops += 1 }
    let (agentOwners, agentModel) = (
      await host.devToolsTabs(sessionID: "s").map(\.owner), try req(host.page(agentID))
    )
    agentModel.performAgentControl(.takeOver)
    try setAgent("active") { stops += 1 }
    let userOwners = await host.devToolsTabs(sessionID: "s").map(\.owner)
    agentModel.performAgentControl(.handBack)
    let idleCtrl = agentModel.agentControl == .idle
    agentModel.performAgentControl(.stop)
    chk(
      agentOwners == ["agent"], userOwners == ["user"], idleCtrl,
      agentModel.agentControl == .user, stops == 1)
    try setAgent("released")
    devWin.groups.liveLimit = 1
    devWin.groups.show(.session("other"))
    chk(host.status(of: agentID)?.agentControl == nil, !devWin.groups.liveSessionIDs.contains("s"))
    for (state, live) in [("idle", true), ("released", false)] {
      try setAgent(state)
      #expect(devWin.groups.liveSessionIDs.contains("s") == live)
    }
    #if os(macOS)
      let kbPage = host.makePage(url: URL(string: "data:text/html,page"))
      let kbModel = try req(host.page(kbPage.id))
      let single = OffscreenWindow(fix.content(kbPage.id, kbPage.state), width: 700, height: 500)
      defer { single.close() }
      #expect(
        await single.waitUntil(timeout: .seconds(3)) {
          (single.window.firstResponder as? NSView).flatMap { resp in
            (kbModel.tab?.keyboardView).map { resp.isDescendant(of: $0) }
          } == true
        })
      let pages = [host.makePage(url: nil), host.makePage(url: nil)]
      let (first, second) = (try req(host.models[pages[0].id]), try req(host.models[pages[1].id]))
      let (row, views) = (NativeStack(.horizontal), pages.map { fix.content($0.id, $0.state) })
      for item in views { row.append(item, share: 1) }
      let screen = OffscreenWindow(row, width: 1000, height: 450)
      defer { screen.close() }
      var cmds = NativeViewContext()
      func select(_ pane: Int, hidden: Int? = nil) {
        for idx in views.indices {
          var ctx = NativeViewContext()
          (ctx.isActiveTabPane, ctx.isTabContentHidden) = (pane == idx, hidden == idx)
          ctx.workspaceCommands = { if let active = $0 { cmds = active } }
          host.update(views[idx], in: ctx)
        }
      }
      select(0)
      #expect(await screen.waitUntil { cmds.activeBrowserTab?.model === first })
      let (firstPage, secondPage) = (try req(first.tab), try req(second.tab))
      select(1)
      let active = try req(cmds.activeBrowserTab)
      active.model.toggleMute()
      chk(active.model === second, second.isMuted, !first.isMuted)
      for (pane, hidden, exp) in [
        (2, nil as Int?, nil as BrowserTabModel?), (0, 0, nil), (0, nil, first),
      ] {
        select(pane, hidden: hidden)
        #expect(cmds.activeBrowserTab?.model === exp)
      }
      chk(first.tab === firstPage, second.tab === secondPage)
    #endif
  }
}
