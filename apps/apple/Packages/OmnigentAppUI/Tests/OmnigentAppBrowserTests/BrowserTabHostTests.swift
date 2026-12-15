import Foundation
import OSLog
import OmnigentAppUI
import OmnigentPlatform
import OmnigentUIComponents
import OmnigentViewTesting
import OmnigentViewTextReading
import Testing

@testable import OmnigentAppBrowser
@testable import OmnigentBrowser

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

  @Test func aNewPageReportsItsAddressAndSavesItsState() throws {
    let fixture = try Fixture()
    defer { fixture.removeDefaults() }
    let host = fixture.host
    let page = host.makePage(url: URL(string: "https://example.com/start"))

    let status = try #require(host.status(of: page.id))
    #expect(status.url?.absoluteString == "https://example.com/start")
    #expect(!status.hasError)
    // One profile: the strip shows no profile dot.
    #expect(status.profileColor == nil)
    let state = try #require(page.state)
    let decoded = try JSONDecoder().decode(BrowserTabRestoreState.self, from: state)
    #expect(decoded.url?.host() == "example.com")
    #expect(try host.snapshot(of: page.id) != nil)
    #expect(host.page(page.id) != nil)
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

  @Test func unknownPagesHaveNoStatusAndCloseToNothing() throws {
    let fixture = try Fixture()
    defer { fixture.removeDefaults() }
    let unknown = UUID()
    #expect(fixture.host.status(of: unknown) == nil)
    #expect(try fixture.host.snapshot(of: unknown) == nil)
    #expect(try fixture.host.close(unknown) == nil)
    // No agent browser here: agent tabs show their placeholder.
    #expect(fixture.host.agentContent(for: "session") == nil)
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
  private struct Unencodable: Error {}

  @Test func aPageAlreadyBuiltIsShownAsIs() throws {
    let fixture = try Fixture()
    defer { fixture.removeDefaults() }
    let page = fixture.host.makePage(url: URL(string: "https://example.com/a"))
    let model = try #require(fixture.host.page(page.id))
    _ = fixture.host.content(for: page.id, restoring: Data("ignored".utf8), navigation: nil) {}
    #expect(fixture.host.page(page.id) === model)
  }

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

  @Test func aSavedPageThatWontDecodeSaysSoAndBuildsNothing() throws {
    let fixture = try Fixture()
    defer { fixture.removeDefaults() }
    let id = UUID()
    let view = fixture.host.content(for: id, restoring: Data("not json".utf8), navigation: nil) {}
    #expect(fixture.host.page(id) == nil)
    let screen = OffscreenWindow(view, width: 500, height: 300)
    defer { screen.close() }
    #expect(try screen.shows("Page Not Restored"))
  }

  @Test func aTabSavedBeforeItsPageHadStateStartsFresh() throws {
    let fixture = try Fixture()
    defer { fixture.removeDefaults() }
    let id = UUID()
    _ = fixture.host.content(for: id, restoring: nil, navigation: nil) {}
    #expect(fixture.host.page(id) != nil)
    #expect(fixture.host.status(of: id) != nil)
  }

  @Test func aNewPageWhoseStateWontEncodeStillOpens() throws {
    let fixture = try Fixture()
    defer { fixture.removeDefaults() }
    fixture.host.encodeState = { _ in throw Unencodable() }
    let page = fixture.host.makePage(url: URL(string: "https://example.com/a"))
    #expect(page.state == nil)
    #expect(fixture.host.page(page.id) != nil)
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

  @Test func aPopupNoSessionCanShowIsClosed() throws {
    let fixture = try Fixture()
    defer { fixture.removeDefaults() }
    let opener = fixture.environment.makeTab(url: URL(string: "https://example.com/a"))
    let popup = fixture.environment.openTab(
      url: URL(string: "https://example.com/b"), profileID: opener.profileID, opener: opener)
    #expect(popup.isClosed)
    #expect(fixture.host.page(popup.id) == nil)
  }

  @Test func aPageClosingItselfWithoutATabJustCloses() throws {
    let fixture = try Fixture()
    defer { fixture.removeDefaults() }
    let window = fixture.window()
    fixture.host.attach(window: UUID(), tabs: window.groups)
    window.tabs.open(.inbox)
    let page = fixture.host.makePage(url: URL(string: "https://example.com/a"))
    let model = try #require(fixture.host.page(page.id))
    fixture.environment.onCloseTab?(model)
    #expect(model.isClosed)
    fixture.environment.onSwitchToTab?(model.id)
    let stray = fixture.environment.makeTab(url: URL(string: "https://example.com/b"))
    fixture.environment.onCloseTab?(stray)
    #expect(stray.isClosed)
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

    @Test func aBuiltPageTakesTypingAndAnEmptyOneLeavesItToTheAddressField() throws {
      let fixture = try Fixture()
      defer { fixture.removeDefaults() }
      fixture.environment.settings.newTabURL = nil
      let empty = try #require(fixture.host.page(fixture.host.makePage(url: nil).id))
      empty.activate()
      #expect(empty.tab != nil)
      #expect(BrowserPageFocus.keyboardView(of: empty) == nil)

      let loaded = try #require(fixture.host.page(fixture.host.makePage(url: Self.localPage).id))
      #expect(BrowserPageFocus.keyboardView(of: loaded) == nil, "the page is not built yet")
      loaded.activate()
      let tab = try #require(loaded.tab)
      #expect(BrowserPageFocus.keyboardView(of: loaded) === tab.keyboardView)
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

    @Test func aPageInTheOtherPaneLeavesTheKeyboardWhereItIs() async throws {
      let fixture = try Fixture()
      defer { fixture.removeDefaults() }
      let page = fixture.host.makePage(url: Self.localPage)
      let model = try #require(fixture.host.page(page.id))
      let screen = OffscreenWindow(
        fixture.host.content(
          for: page.id, restoring: page.state, navigation: nil,
          in: NativeViewContext().setting(\.isActiveTabPane, false)
        ) {},
        width: 700, height: 500)
      defer { screen.close() }
      #expect(try await settle(screen) { model.tab != nil })
      // Longer than the wait before a shown page takes the keyboard.
      #expect(try await !settle(screen, for: 0.5) { hasKeyboard(model, in: screen.window) })
    }

    @Test func anEmptyPageShownLeavesTheKeyboardToTheAddressField() async throws {
      let fixture = try Fixture()
      defer { fixture.removeDefaults() }
      fixture.environment.settings.newTabURL = nil
      let page = fixture.host.makePage(url: nil)
      let model = try #require(fixture.host.page(page.id))
      let screen = OffscreenWindow(
        fixture.host.content(for: page.id, restoring: page.state, navigation: nil) {},
        width: 700, height: 500)
      defer { screen.close() }
      #expect(try await settle(screen) { screen.window.firstResponder is NSText })
      #expect(try await !settle(screen, for: 0.5) { hasKeyboard(model, in: screen.window) })
    }
  }
#endif
