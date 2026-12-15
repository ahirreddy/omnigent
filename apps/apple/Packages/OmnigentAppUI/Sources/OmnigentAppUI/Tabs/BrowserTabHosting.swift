public import Foundation
public import OmnigentPlatform
public import OmnigentStores
public import OmnigentUIComponents

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// What a browser tab shows in the strip.
nonisolated public struct BrowserTabStatus: Hashable, Sendable {
  /// The page title, or the host while it loads.
  public var title: String
  /// The committed URL.
  public var url: URL?
  /// Loading.
  public var isLoading: Bool
  /// Playing (or muted) audio.
  public var isAudible: Bool
  /// The page failed to load.
  public var hasError: Bool
  /// The favicon (PNG).
  public var favicon: Data?
  /// The browser profile's color.
  public var profileColor: NativeColor?
  /// An agent driving the page over DevTools.
  public var agentControl: TabAgentControl?

  /// Creates a status.
  /// - Parameters:
  ///   - title: Title.
  ///   - url: URL.
  ///   - isLoading: Loading.
  ///   - isAudible: Audio.
  ///   - hasError: Failed.
  ///   - favicon: Favicon.
  ///   - profileColor: Profile color.
  ///   - agentControl: An agent driving the page.
  public init(
    title: String, url: URL? = nil, isLoading: Bool = false, isAudible: Bool = false,
    hasError: Bool = false, favicon: Data? = nil, profileColor: NativeColor? = nil,
    agentControl: TabAgentControl? = nil
  ) {
    self.title = title
    self.url = url
    self.isLoading = isLoading
    self.isAudible = isAudible
    self.hasError = hasError
    self.favicon = favicon
    self.profileColor = profileColor
    self.agentControl = agentControl
  }
}

/// The app's controls a browser page shows beside its address field where it hides the app's
/// navigation bar (iPhone): back to the session list and the tab overview.
public struct BrowserTabNavigation {
  /// Shows the session list.
  public var showSessions: @MainActor () -> Void
  /// The tab overview button, with the tab count.
  public var tabsButton: @MainActor (NativeViewContext) -> NativeView

  /// Creates the controls.
  /// - Parameters:
  ///   - showSessions: Shows the session list.
  ///   - tabsButton: The tab overview button.
  public init(
    showSessions: @escaping @MainActor () -> Void,
    tabsButton: @escaping @MainActor (NativeViewContext) -> NativeView
  ) {
    self.showSessions = showSessions
    self.tabsButton = tabsButton
  }
}

/// The app's browser, for browser tabs. The Mac app implements it over `OmnigentBrowser`; builds
/// without a browser pass `nil` and the tab system offers no Browser.
///
/// Pages are keyed by the tab's browser id and live app-wide; each is in one window's tabs. A
/// page is built only when its tab is first shown.
@MainActor
public protocol BrowserTabHosting: AnyObject {
  /// A new page at `url` (the server's web app when `nil`), returning its id and initial state.
  /// - Parameter url: The first page.
  /// - Returns: The page id and its restore state.
  func makePage(url: URL?) -> (id: UUID, state: Data?)

  /// The page's content view, restoring it from `state` the first time it is shown.
  /// - Parameters:
  ///   - id: The page.
  ///   - state: Its saved restore state.
  ///   - navigation: The app's controls for the page's address row, where it hides the
  ///     navigation bar (iPhone).
  ///   - context: The pane's current visibility and navigation actions.
  ///   - onChange: Called when the page's title, URL or history changes, to save the tab.
  /// - Returns: The view.
  func content(
    for id: UUID, restoring state: Data?, navigation: BrowserTabNavigation?,
    in context: NativeViewContext, onChange: @escaping @MainActor () -> Void
  ) -> NativeView

  /// Reuses the mounted browser as focus or visibility changes.
  func update(_ view: NativeView, in context: NativeViewContext)

  /// The strip's status of a live page, or `nil` before it is built.
  /// - Parameter id: The page.
  /// - Returns: The status.
  func status(of id: UUID) -> BrowserTabStatus?

  /// The page a regular conversation link may reuse in the current default profile.
  /// - Parameter id: A live page id.
  /// - Returns: The current or initially requested address, or `nil` for an ineligible page.
  func reusableLinkURL(of id: UUID) -> URL?

  /// The live page's restore state, or `nil` before it is built.
  /// - Parameter id: The page.
  /// - Returns: The state.
  /// - Throws: When the state cannot be encoded.
  func snapshot(of id: UUID) throws -> Data?

  /// Closes a live page and returns its final restore state.
  /// - Parameter id: The page.
  /// - Returns: The state, or `nil` when the page was never built.
  /// - Throws: When the state cannot be encoded.
  func close(_ id: UUID) throws -> Data?

  /// The page an agent drives for a session, read-only; `nil` when the agent has none here.
  /// - Parameters:
  ///   - sessionID: The session.
  ///   - context: The pane's current visibility and navigation actions.
  /// - Returns: The view.
  func agentContent(for sessionID: String, in context: NativeViewContext) -> NativeView?

  /// Connects a window's tabs, so pages a page opens (popups, "Open Link in New Tab") become tabs
  /// beside the opener, in its session, and the omnibox's "Switch to tab" selects one.
  /// - Parameters:
  ///   - window: The window.
  ///   - tabs: Its sessions' tabs.
  func attach(window: UUID, tabs: SessionTabGroups)

  /// Whether a window other than `window` has a tab for the page, so `window` must not show it.
  /// - Parameters:
  ///   - id: The page.
  ///   - window: The window asking.
  /// - Returns: `true` when another window holds it.
  func isPageShown(_ id: UUID, outside window: UUID) -> Bool

  /// Disconnects a window.
  /// - Parameter window: The window.
  func detach(window: UUID)

  /// Connects a window's design request outbox, so Annotate and Draw on its pages send to the
  /// session each page belongs to.
  /// - Parameters:
  ///   - window: The window.
  ///   - outbox: Its outbox.
  func attachDesignRequests(window: UUID, outbox: DesignRequestOutbox)

  /// Whether a live page can step through its history: back (`-1`) or forward (`1`).
  /// - Parameters:
  ///   - id: The page.
  ///   - offset: The direction.
  /// - Returns: `true` when there is a page that way.
  func canStep(_ id: UUID, by offset: Int) -> Bool

  /// Returns a page the user took over to the agent after completing a browser handoff.
  func finishHandoff(on id: UUID)

  /// Steps a live page back (`-1`) or forward (`1`) through its history.
  /// - Parameters:
  ///   - id: The page.
  ///   - offset: The direction.
  func step(_ id: UUID, by offset: Int)
}

extension BrowserTabHosting {
  /// A single-profile host can match any live, healthy page a person controls.
  public func reusableLinkURL(of id: UUID) -> URL? {
    guard let page = status(of: id), page.agentControl == nil, !page.hasError else { return nil }
    return page.url
  }

  /// Hosts without agent input have no page ownership to return.
  public func finishHandoff(on id: UUID) {}

  /// A host whose pages have no design tools.
  public func attachDesignRequests(window: UUID, outbox: DesignRequestOutbox) {}

  /// A host whose pages keep no history.
  public func canStep(_ id: UUID, by offset: Int) -> Bool { false }

  /// A host whose pages keep no history.
  public func step(_ id: UUID, by offset: Int) {}
}
