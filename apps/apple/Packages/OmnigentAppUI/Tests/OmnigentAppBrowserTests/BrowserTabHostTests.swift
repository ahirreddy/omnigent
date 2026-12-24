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

/// The browser host both apps share: pages keyed by tab, the window's ``TabStore`` as the only
/// closed-tabs stack, and pages a page opens landing in the opener's window.
@MainActor
struct BrowserTabHostTests {
  /// A host over an in-memory browser with the system engine, the only engine on iOS.
  struct Fixture {
    let environment: BrowserEnvironment
    let host: BrowserTabHost
    let suite = "BrowserTabHostTests.\(UUID().uuidString)"

    init() throws {
      let defaults = try #require(UserDefaults(suiteName: suite))
      let provider = DefaultBrowserEngineProvider()
      environment = BrowserEnvironment(
        directory: nil, provider: provider,
        preferences: BrowserPreferences(defaults: defaults, provider: provider),
        defaults: defaults)
      host = BrowserTabHost(
        environment: environment, agent: nil,
        logger: Logger(subsystem: "tests", category: "tabs"))
    }

    /// A window showing `session`, whose closed browser tabs keep the page's final state, as
    /// the app's. Returns the window and the session's tabs.
    func window(session: String = "s") -> (groups: SessionTabGroups, tabs: TabStore) {
      let groups = SessionTabGroups()
      let host = host
      groups.willClose = { tab in
        guard case .browser(let id) = tab.content else { return tab }
        var closed = tab
        do {
          closed.browserState = try host.close(id)
        } catch {
          Issue.record("closing the page failed: \(error)")
        }
        return closed
      }
      host.attach(window: UUID(), tabs: groups)
      groups.show(.session(session))
      return (groups, groups.group(session))
    }

    func removeDefaults() {
      UserDefaults().removePersistentDomain(forName: suite)
    }
  }

  @Test func closedPagesLiveOnlyInTheTabStore() throws {
    let fixture = try Fixture()
    defer { fixture.removeDefaults() }
    let host = fixture.host
    let environment = fixture.environment
    let tabs = fixture.window().tabs

    let page = host.makePage(url: URL(string: "https://example.com/docs"))
    let tab = tabs.open(.browser(browserID: page.id), browserState: page.state)
    tabs.close(tab.id)
    #expect(tabs.closed.map(\.id) == [tab.id])
    #expect(tabs.closed.first?.browserState != nil)
    #expect(environment.recentlyClosed.states.isEmpty)

    // Reopen through the tab store, build the page again, and close it a second time.
    let reopened = try #require(tabs.reopenClosed())
    #expect(reopened.content == .browser(browserID: page.id))
    #expect(tabs.closed.isEmpty)
    _ = host.content(for: page.id, restoring: reopened.browserState, navigation: nil) {}
    #expect(host.status(of: page.id)?.url?.host() == "example.com")
    tabs.close(reopened.id)
    #expect(tabs.closed.count == 1)
    #expect(environment.recentlyClosed.states.isEmpty)
    #expect(environment.reopenClosedTab() == nil)
  }

  @Test func conversationLinksUseOnlyLivePersonalPagesInTheCurrentProfile() throws {
    let fixture = try Fixture()
    defer { fixture.removeDefaults() }
    let url = try #require(URL(string: "https://example.com/?review=1#notes"))
    let page = fixture.host.makePage(url: url)
    let model = try #require(fixture.host.page(page.id))
    #expect(!model.isActivated && fixture.host.reusableLinkURL(of: page.id) == url)
    model.setAgentControl(.idle)
    #expect(fixture.host.reusableLinkURL(of: page.id) == nil)
    model.setAgentControl(nil)
    let profiles = fixture.environment.profiles
    let original = profiles.defaultProfileID
    let work = try profiles.create(name: "Work", color: .green)
    try profiles.setDefault(work.id)
    #expect(fixture.host.reusableLinkURL(of: page.id) == nil)
    try profiles.setDefault(original)
    #expect(fixture.host.reusableLinkURL(of: page.id) == url)
    _ = try fixture.host.close(page.id)
    #expect(fixture.host.reusableLinkURL(of: page.id) == nil)
  }

  @Test func pagesOpenedByAPageJoinTheOpenersWindow() throws {
    let fixture = try Fixture()
    defer { fixture.removeDefaults() }
    let host = fixture.host
    let first = fixture.window(session: "one").tabs
    let second = fixture.window(session: "two").tabs
    let page = host.makePage(url: URL(string: "https://example.com/a"))
    let openerTab = second.open(
      .browser(browserID: page.id), browserState: page.state, browserLinkSessionID: "child")
    second.open(.newTab)
    let opener = try #require(host.page(page.id))

    let popup = fixture.environment.openTab(
      url: URL(string: "https://example.com/b"), profileID: opener.profileID, opener: opener)
    #expect(first.tabs.count == 1, "the other window keeps just its chat")
    let adopted = try #require(second.selected)
    #expect(adopted.content == .browser(browserID: popup.id))
    #expect(adopted.browserState != nil)
    #expect(adopted.browserLinkSessionID == "child")
    #expect(host.status(of: popup.id)?.url?.path() == "/b")

    // A background tab joins without taking the selection.
    second.select(openerTab.id)
    let background = fixture.environment.openTab(
      url: URL(string: "https://example.com/c"), profileID: opener.profileID, opener: opener,
      disposition: .backgroundTab)
    #expect(second.selectedID == openerTab.id)
    #expect(
      second.tabs.first { $0.content == .browser(browserID: background.id) }?.browserLinkSessionID
        == "child")
  }

  @Test func switchToTabAndWindowCloseActOnTheTab() throws {
    let fixture = try Fixture()
    defer { fixture.removeDefaults() }
    let host = fixture.host
    let tabs = fixture.window().tabs
    let page = host.makePage(url: URL(string: "https://example.com/a"))
    let tab = tabs.open(.browser(browserID: page.id), browserState: page.state)
    tabs.open(.newTab)
    let model = try #require(host.page(page.id))

    fixture.environment.onSwitchToTab?(model.id)
    #expect(tabs.selectedID == tab.id)

    // The page called `window.close()`: its tab closes, and the page with it.
    fixture.environment.onCloseTab?(model)
    #expect(!tabs.tabs.contains { $0.id == tab.id })
    #expect(host.page(page.id) == nil)
  }

  @Test func closingAWindowClosesItsPages() throws {
    let fixture = try Fixture()
    defer { fixture.removeDefaults() }
    let host = fixture.host
    let groups = SessionTabGroups()
    let window = UUID()
    host.attach(window: window, tabs: groups)
    let page = host.makePage(url: URL(string: "https://example.com/a"))
    groups.group("s").open(.browser(browserID: page.id), browserState: page.state)
    #expect(host.isPageShown(page.id, outside: UUID()))
    #expect(!host.isPageShown(page.id, outside: window))

    host.windowClosed(window)
    #expect(host.page(page.id) == nil)
    #expect(fixture.environment.recentlyClosed.states.isEmpty)
  }
}

/// Pages that aren't where the window expects them.
extension BrowserTabHostTests {
  @Test func restoredWindowCopiesHaveIndependentPageIdentities() throws {
    let fixture = try Fixture()
    defer { fixture.removeDefaults() }
    let original = fixture.host.makePage(url: nil)
    let assignedID = UUID()
    let copy = try fixture.host.restore(assignedID, from: original.state)
    #expect(copy.id == assignedID)
    #expect(copy.snapshotForRestore().id != original.id)
    _ = try fixture.host.close(assignedID)
    #expect(fixture.host.page(original.id)?.id == original.id)
  }

  @Test func aDetachedWindowNoLongerShowsItsPages() throws {
    let fixture = try Fixture()
    defer { fixture.removeDefaults() }
    let groups = SessionTabGroups()
    let window = UUID()
    fixture.host.attach(window: window, tabs: groups)
    let page = fixture.host.makePage(url: URL(string: "https://example.com/a"))
    groups.group("s").open(.browser(browserID: page.id), browserState: page.state)
    #expect(fixture.host.isPageShown(page.id, outside: UUID()))
    fixture.host.detach(window: window)
    #expect(!fixture.host.isPageShown(page.id, outside: UUID()))
    // Without the window, its page stays open for the window that comes back.
    #expect(fixture.host.page(page.id) != nil)
    fixture.host.windowClosed(window)
    #expect(fixture.host.page(page.id) != nil)
  }
}

#if os(macOS)
  /// Which page takes the keyboard when its tab shows, so typing reaches it without a click.
  extension BrowserTabHostTests {
    /// A page that loads without the network.
    private static let localPage = URL(string: "data:text/html,page")

    /// Runs the window and the page's tasks, which need the main actor free, until `condition`
    /// holds or `seconds` pass.
    private func settle<Content>(
      _ screen: OffscreenWindow<Content>, for seconds: Double = 3, until condition: () -> Bool
    ) async throws -> Bool {
      let deadline = ContinuousClock.now + .seconds(seconds)
      while !condition(), ContinuousClock.now < deadline {
        screen.settle(0.005)
        try await Task.sleep(for: .milliseconds(5))
      }
      return condition()
    }

    /// Whether the keyboard is in `model`'s page.
    private func hasKeyboard(_ model: BrowserTabModel, in window: NSWindow) -> Bool {
      guard let page = model.tab?.keyboardView, let responder = window.firstResponder as? NSView
      else { return false }
      return responder.isDescendant(of: page)
    }

    @Test func aPageShownInTheFocusedPaneTakesTheKeyboard() async throws {
      let fixture = try Fixture()
      defer { fixture.removeDefaults() }
      let page = fixture.host.makePage(url: Self.localPage)
      let model = try #require(fixture.host.page(page.id))
      let screen = OffscreenWindow(
        fixture.host.content(for: page.id, restoring: page.state, navigation: nil) {},
        width: 700, height: 500)
      defer { screen.close() }
      #expect(try await settle(screen) { hasKeyboard(model, in: screen.window) })
    }
  }
#endif

// MARK: - Design Requests

/// Annotate and Draw from a browser page: the request goes to the window's outbox for the
/// session whose tabs hold the page, worded as the web's message, and the page hears how it went.
@MainActor
struct BrowserTabHostDesignTests {
  @Test func aPagesRequestGoesToItsSessionAsTheWebWordsIt() async throws {
    let fixture = try BrowserTabHostTests.Fixture()
    defer { fixture.removeDefaults() }
    let groups = SessionTabGroups()
    let window = UUID()
    fixture.host.attach(window: window, tabs: groups)
    var delivered: [DesignOutboxRequest] = []
    let outbox = DesignRequestOutbox(
      timing: .init(poll: .milliseconds(5), turnStart: .milliseconds(10)),
      isRunning: { _ in false },
      owner: { DesignOutboxOwner(server: "https://agents.example.com", account: "ada") },
      deliver: { delivered.append($0) })
    fixture.host.attachDesignRequests(window: window, outbox: outbox)
    let page = fixture.host.makePage(url: URL(string: "https://app.example.test/a?secret=1"))
    groups.group("conv_a").open(.browser(browserID: page.id), browserState: page.state)
    let model = try #require(fixture.host.page(page.id))
    #expect(fixture.environment.designRequestSender != nil)

    let element = BrowserDesignElement(tag: "h1", text: "Welcome")
    try fixture.host.queueDesignRequest(
      BrowserDesignRequest(
        content: .element(element, request: "Bigger"), pageURL: model.url,
        screenshotPNG: Data([1])),
      from: model)
    try await waitFor { !delivered.isEmpty }
    let sent = try #require(delivered.first)
    #expect(sent.sessionID == "conv_a" && sent.tool == .annotate)
    #expect(sent.label == "Annotate h1 \"Welcome\"")
    #expect(sent.text.hasPrefix("Bigger\n\n---\n[Design Mode \u{2014} modify this element"))
    #expect(sent.files.map(\.name) == ["design-element.png"])
    try await waitFor { model.designTools.notice?.message == DesignRequestOutbox.Copy.sent }

    let drawing = BrowserDesignRequest(
      content: .drawing(note: "", marks: 2), pageURL: model.url, screenshotPNG: Data([2]))
    #expect(DesignRequestMessage.text(drawing).contains("Page: https://app.example.test\n"))
    #expect(DesignRequestMessage.files(drawing).first?.name == "design-drawing.png")
    let unshot = BrowserDesignRequest(
      content: .element(element, request: "Bigger"), pageURL: nil, screenshotPNG: nil)
    #expect(DesignRequestMessage.text(unshot).contains(DesignToolPrompt.noScreenshotLine))
    #expect(DesignRequestMessage.files(unshot).isEmpty)
  }

  private func waitFor(_ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(5)
    while !condition() {
      guard ContinuousClock.now < deadline else {
        Issue.record("the condition never held")
        return
      }
      try await Task.sleep(for: .milliseconds(10))
    }
  }
}

// MARK: - DevTools

/// The browser host's directory for an agent's DevTools proxy: the agent's state on a page's
/// badge and strip, the user's Take Over and Stop, and pages outside the session.
@MainActor
struct BrowserTabHostDevToolsTests {
  typealias Fixture = BrowserTabHostTests.Fixture

  /// Counts the agent strip's Stop.
  @MainActor
  final class Stops {
    var count = 0
  }

  /// A page the agent's DevTools directory knows by target, in session `s`'s tabs.
  private func agentPage(_ fixture: Fixture, tabs: TabStore) -> (id: UUID, tab: AppTab) {
    let page = fixture.host.makePage(url: URL(string: "https://example.com/inbox"))
    let tab = tabs.open(.browser(browserID: page.id), select: false, browserState: page.state)
    _ = fixture.host.content(for: page.id, restoring: page.state, navigation: nil) {}
    fixture.host.devToolsTargets[page.id] = "TARGET-1"
    return (page.id, tab)
  }

  @Test func theAgentsStateBadgesThePageAndNeverOverridesTheUser() async throws {
    let fixture = try Fixture()
    defer { fixture.removeDefaults() }
    let host = fixture.host
    let (id, _) = agentPage(fixture, tabs: fixture.window().tabs)
    let stops = Stops()

    try host.setDevToolsAgentState(
      sessionID: "s", targetID: "TARGET-1", state: "active", stopTurn: { stops.count += 1 })
    #expect(host.status(of: id)?.agentControl == .active)
    #expect(await host.devToolsTabs(sessionID: "s").map(\.owner) == ["agent"])

    let model = try #require(host.page(id))
    model.performAgentControl(.takeOver)
    try host.setDevToolsAgentState(
      sessionID: "s", targetID: "TARGET-1", state: "active", stopTurn: { stops.count += 1 })
    #expect(host.status(of: id)?.agentControl == .user)
    #expect(await host.devToolsTabs(sessionID: "s").map(\.owner) == ["user"])

    model.performAgentControl(.handBack)
    #expect(model.agentControl == .idle)
    model.performAgentControl(.stop)
    #expect(model.agentControl == .user && stops.count == 1)

    try host.setDevToolsAgentState(
      sessionID: "s", targetID: "TARGET-1", state: "released", stopTurn: {})
    #expect(host.status(of: id)?.agentControl == nil)
  }

  /// The agent's directory requests arrive on the session's stream, so a session whose tab the
  /// agent holds stays open after the window moves on, until the agent lets go.
  @Test func aSessionStaysOpenWhileTheAgentHoldsItsTab() throws {
    let fixture = try Fixture()
    defer { fixture.removeDefaults() }
    let window = fixture.window()
    _ = agentPage(fixture, tabs: window.tabs)
    window.groups.liveLimit = 1
    window.groups.show(.session("other"))
    #expect(!window.groups.liveSessionIDs.contains("s"))

    try fixture.host.setDevToolsAgentState(
      sessionID: "s", targetID: "TARGET-1", state: "idle", stopTurn: {})
    #expect(window.groups.liveSessionIDs.contains("s"))

    try fixture.host.setDevToolsAgentState(
      sessionID: "s", targetID: "TARGET-1", state: "released", stopTurn: {})
    #expect(!window.groups.liveSessionIDs.contains("s"))
  }
}

// MARK: - Pane Commands

#if os(macOS)
  @MainActor
  struct BrowserPaneCommandTests {
    @Test(
      "Browser commands and sheets follow the visible selected pane while both pages stay mounted")
    func followsPane() async throws {
      let fixture = try BrowserTabHostTests.Fixture()
      defer { fixture.removeDefaults() }
      let host = fixture.host
      let pages = [host.makePage(url: nil), host.makePage(url: nil)]
      let first = try #require(host.models[pages[0].id])
      let second = try #require(host.models[pages[1].id])
      var commands = NativeViewContext()
      let row = NativeStack(.horizontal)
      let views = pages.map { page in
        host.content(for: page.id, restoring: page.state, navigation: nil) {}
      }
      for view in views { row.append(view, share: 1) }
      let screen = OffscreenWindow(row, width: 1000, height: 450)
      defer { screen.close() }
      func select(_ pane: Int, hidden: Int? = nil) {
        for index in views.indices {
          var context = NativeViewContext()
          context.isActiveTabPane = pane == index
          context.isTabContentHidden = hidden == index
          context.workspaceCommands = { if let active = $0 { commands = active } }
          host.update(views[index], in: context)
        }
      }
      select(0)
      #expect(await screen.waitUntil { commands.activeBrowserTab?.model === first })
      let firstPage = try #require(first.tab)
      let secondPage = try #require(second.tab)
      select(1)
      let active = try #require(commands.activeBrowserTab)
      #expect(active.model === second)
      active.model.toggleMute()
      #expect(second.isMuted)
      #expect(!first.isMuted)
      select(2)
      #expect(commands.activeBrowserTab == nil)
      select(0, hidden: 0)
      #expect(commands.activeBrowserTab == nil)
      select(0)
      #expect(commands.activeBrowserTab?.model === first)
      #expect(first.tab === firstPage)
      #expect(second.tab === secondPage)
    }
  }
#endif
