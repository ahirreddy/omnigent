import Foundation
import OmnigentCoreFFI
import OmnigentRemoteBrowser
import OmnigentStores
import OmnigentTestSupport
import OmnigentUIComponents
import OmnigentViewTesting
import Testing

@testable import OmnigentAppUI

@Suite("Remote browser tabs")
struct RemoteBrowserTabTests {
  @Test("Saved private viewers retain their tab identity and never become hosted tabs")
  func restorePrivateViewer() throws {
    let viewer = AppTab(content: .remoteBrowser(sessionID: "a", tabID: "session:example-chrome"))
    let hosted = AppTab(content: .remoteBrowser(sessionID: "a", tabID: "page-chrome"))
    let shared = AppTab(
      content: .remoteBrowser(sessionID: "a", tabID: RemoteBrowserTabs.chromeTabID))
    let snapshot = TabWindowSnapshot(
      tabs: [viewer, hosted, shared], selectedID: viewer.id, closed: [viewer])
    let data = try JSONEncoder().encode(snapshot)
    let restored = try JSONDecoder().decode(TabWindowSnapshot.self, from: data)
    var expected = viewer
    expected.content = .remoteBrowser(sessionID: "a", tabID: RemoteBrowserTabs.sandboxTabID)
    #expect(restored.tabs == [expected, hosted, shared])
    #expect(restored.selectedID == viewer.id)
    #expect(restored.closed == [expected])
  }

  @Test("A remote tab belongs to its session, focuses an existing tab, and round-trips")
  func content() throws {
    let content = AppTabContent.remoteBrowser(sessionID: "conv_a", tabID: "btab_1")
    #expect(content.kind == .remoteBrowser)
    #expect(content.sessionID == "conv_a")
    #expect(content.focusesExisting)
    #expect(content.destination == nil)
    let record = RemoteBrowserTabRecord(url: "https://github.com/login", profile: "work")
    let tab = AppTab(content: content, title: "Sign in", browserState: try record.encoded())
    let decoded = try JSONDecoder().decode(AppTab.self, from: JSONEncoder().encode(tab))
    #expect(decoded == tab)
    #expect(RemoteBrowserTabContainer.record(decoded) == record)
  }

  @Test("A tab without a readable record shows no last page")
  func unreadableRecord() {
    let tab = AppTab(
      content: .remoteBrowser(sessionID: "conv_a", tabID: "btab_1"), browserState: Data("{}".utf8))
    #expect(RemoteBrowserTabContainer.record(tab) == nil)
    #expect(RemoteBrowserTabContainer.record(AppTab(content: .newTab)) == nil)
  }

  @Test("The server offers remote tabs; a default forces them or turns on the fixture host")
  func availability() throws {
    let name = "RemoteBrowserTabTests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    #expect(RemoteBrowserAvailability.connector(core: nil, defaults: defaults) == nil)
    #expect(!RemoteBrowserAvailability.forced(defaults: defaults))
    defaults.set(true, forKey: RemoteBrowserAvailability.enabledDefault)
    #expect(RemoteBrowserAvailability.connector(core: nil, defaults: defaults) == nil)
    #expect(RemoteBrowserAvailability.forced(defaults: defaults))
    defaults.set(true, forKey: RemoteBrowserAvailability.fixtureDefault)
    let connector = RemoteBrowserAvailability.connector(core: nil, defaults: defaults)
    #expect(connector === FixtureRemoteBrowser.shared)
  }
}

extension WindowTabsActionsTests {
  @Test("Sandbox Chrome is offered only on a matching host and opens one private viewer")
  func sandboxLaunch() async throws {
    let window = try await window()
    let session = window.session
    session.tabs.open(.chat(sessionID: "conv_a"))
    let remote = try #require(session.remoteBrowsers)
    remote.backend = nil
    session.remoteBrowserOfferAccount = session.connection.connectedServer?.accountId
    session.sandboxChromeProvider = "example"
    session.sandboxChromeHosts = ["other"]
    #expect(window.tabs.newTabState.remoteBrowserIssue == .sandboxUnavailable)
    #expect(window.tabs.sessionlessTabOptions().isEmpty)
    session.sandboxChromeHosts = ["mac"]
    #expect(window.tabs.newTabState.usesRemoteChrome)
    #expect(window.tabs.newTabState.remoteBrowserIssue == nil)
    #expect(window.tabs.newTabActions(replacing: nil).openRemoteBrowser != nil)
    let group = session.tabs.group("conv_a")
    for _ in 0..<2 {
      let tab = group.open(.newTab)
      await window.tabs.openRemoteBrowser(
        in: "conv_a", profile: "default", replacing: tab.id, requiring: .newTab)
      #expect(
        group.selected?.content
          == .remoteBrowser(
            sessionID: "conv_a", tabID: RemoteBrowserTabs.sandboxTabID))
      #expect(group.tabs.count == 2)
    }
    session.remoteBrowserOfferAccount = "other"
    #expect(session.chromeTabID(in: "conv_a") == nil)
    #expect(window.tabs.newTabState.remoteBrowserIssue == .unconfirmed)
    session.remoteBrowserOfferAccount = session.connection.connectedServer?.accountId
    remote.backend = .chrome
    #expect(session.chromeTabID(in: "conv_a") == RemoteBrowserTabs.chromeTabID)
    remote.backend = .hostedTab
    #expect(session.chromeTabID(in: "conv_a") == nil)
    #expect(window.failures.messages.isEmpty)
    _ = remote.store(sessionID: "conv_a", tabID: RemoteBrowserTabs.sandboxTabID, record: nil)
    session.connection.disconnect()
    try await eventually("the previous sign-in's Sandbox viewer to detach") {
      remote.existingStore(sessionID: "conv_a", tabID: RemoteBrowserTabs.sandboxTabID) == nil
    }
    #expect(session.sandboxChromeHosts.isEmpty)
    #expect(session.remoteBrowserOfferAccount == nil)
    #expect(remote.backend == nil)
  }

  @Test("Remote Chrome focuses one stream per session without a legacy create request")
  func chromeStreamLaunch() async throws {
    let window = try await window()
    window.session.tabs.open(.chat(sessionID: "conv_a"))
    window.server.route("/v1/info", .json(#"{"features":{"chrome_browser":true}}"#))
    await window.session.loadRemoteBrowserProfiles("conv_a")
    let remote = try #require(window.session.remoteBrowsers)
    #expect(remote.backend == .chrome)
    #expect(window.tabs.newTabState.usesRemoteChrome)
    #expect(window.tabs.newTabActions(replacing: nil).openRemoteBrowser != nil)
    #expect(window.session.remoteBrowserTarget(in: "conv_a", chrome: true)?.mode == .control)
    let group = window.session.tabs.group("conv_a")
    let expected = AppTabContent.remoteBrowser(
      sessionID: "conv_a", tabID: RemoteBrowserTabs.chromeTabID)
    for _ in 0..<2 {
      let page = group.open(.newTab)
      await window.tabs.openRemoteBrowser(
        in: "conv_a", profile: "default", replacing: page.id, requiring: .newTab)
      #expect(group.selected?.content == expected)
      #expect(group.tabs.count == 2)
      #expect(group.remoteBrowserLaunchErrors.isEmpty)
    }
    #expect(window.failures.messages.isEmpty)
  }

  @Test("A refused launch can retry in the same New Tab page")
  func retryRemoteLaunch() async throws {
    let window = try await window()
    let path = "/v1/sessions/conv_a/resources/browsers"
    window.session.tabs.open(.chat(sessionID: "conv_a"))
    let group = window.session.tabs.group("conv_a")
    window.server.route(
      path, method: "POST", .json(#"{"detail":"runner unavailable"}"#, status: 503))
    window.session.remoteBrowsers?.offered = true
    let launch = try #require(window.tabs.newTabActions(replacing: nil).openRemoteBrowser)
    launch("work")
    try await eventually("the refusal") { !group.remoteBrowserLaunchErrors.isEmpty }
    let page = try #require(group.selected)
    #expect(page.content == .newTab && group.openingRemoteBrowsers.isEmpty)
    #expect(window.failures.messages.isEmpty)
    window.server.route(
      path, method: "POST",
      .json(
        #"{"id":"btab_retry","type":"browser","metadata":{"url":"about:blank","profile":"work"}}"#))
    await window.tabs.openRemoteBrowser(in: "conv_a", profile: "work", replacing: page.id)
    #expect(group.selectedID == page.id)
    #expect(group.selected?.content == .remoteBrowser(sessionID: "conv_a", tabID: "btab_retry"))
    #expect(group.tabs.count == 2)
    #expect(group.remoteBrowserLaunchErrors.isEmpty)
  }

  @Test(
    "A pending remote launch stays in its pane or closes its unused stream",
    arguments: [false, true])
  func pendingRemoteLaunch(close: Bool) async throws {
    let window = try await window()
    let path = "/v1/sessions/conv_a/resources/browsers"
    let closedPath = path + "/btab_one"
    window.server.route(
      path, method: "POST",
      .json(#"{"id":"btab_one","type":"browser","metadata":{"url":"about:blank"}}"#))
    window.server.route(closedPath, method: "DELETE", .json(#"{"id":"btab_one","deleted":true}"#))
    let gate = window.server.hold(path, method: "POST")
    defer { gate.release() }
    window.session.tabs.open(.chat(sessionID: "conv_a"))
    let group = window.session.tabs.group("conv_a")
    window.session.remoteBrowsers?.offered = true
    let launch = try #require(window.tabs.newTabActions(replacing: nil).openRemoteBrowser)
    launch("default")
    try await eventually("the provisioning request") {
      !window.server.requests("POST", path).isEmpty
    }
    let pending = try #require(group.selected)
    #expect(pending.content == .newTab && group.openingRemoteBrowsers[pending.id] != nil)
    await window.tabs.openRemoteBrowser(in: "conv_a", profile: "default", replacing: pending.id)
    #expect(window.server.requests("POST", path).count == 1)
    group.show(pending.id, in: .trailing)
    group.focus(.leading)
    if close { group.requestClose(pending.id) }
    window.session.tabs.show(.session("conv_b"))
    gate.release()
    try await eventually("the launch to finish") {
      close
        ? !window.server.requests("DELETE", closedPath).isEmpty
        : group.openingRemoteBrowsers.isEmpty
    }
    #expect(window.session.tabs.currentSessionID == "conv_b")
    #expect(group.openingRemoteBrowsers.isEmpty)
    if close {
      #expect(group.tab(pending.id) == nil)
      #expect(window.server.requests("DELETE", closedPath).count == 1)
    } else {
      #expect(
        group.tab(pending.id)?.content == .remoteBrowser(sessionID: "conv_a", tabID: "btab_one"))
      #expect(group.pane(of: pending.id) == .trailing)
      #expect(group.selectedID != pending.id)
      #expect(window.server.requests("DELETE", closedPath).isEmpty)
    }
    #expect(window.failures.messages.isEmpty)
  }
}
