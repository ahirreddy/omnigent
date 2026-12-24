public import Foundation
public import OmnigentPlatform
public import OmnigentStores
public import OmnigentUIComponents

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// What a tab shows, with the identifiers that are persisted to restore it.
nonisolated public enum AppTabContent: Hashable, Sendable, Codable {
  /// The new-tab page.
  case newTab
  /// The new-session form.
  case newSession
  /// The new-session form adding a nested agent beside `sourceID`.
  case nestedSession(sourceID: String)
  /// The Inbox.
  case inbox
  /// The Canvas.
  case canvas
  /// Automations.
  case automations
  /// Workflows.
  case workflows
  /// Usage.
  case usage
  /// An extension's page, by the extension and the page's route.
  case extensionPage(extensionID: String, route: String)
  /// A project's board, by its folder id.
  case project(folderID: String)
  /// A saved desktop session grid.
  case grid(id: String)
  /// A session's conversation.
  case chat(sessionID: String)
  /// The session’s linked pull requests, or the selected provider URL.
  case pullRequest(sessionID: String, url: String?, commit: String? = nil)
  /// A user shell of a session.
  case terminal(sessionID: String, terminalID: String)
  /// A session harness's own TUI, in tabs saved before the chat showed it; dropped on load.
  case harness(sessionID: String)
  /// A side question from a session's transcript.
  case sideChat(sessionID: String, rowID: String)
  /// A side chat forked from `parentID`, showing only its own turns; `childID` is `nil` until
  /// its first message creates it.
  case sideChatSession(parentID: String, childID: String?)
  /// A sub-agent's whole chat, opened from the session it runs under and shown in that
  /// session's tabs; `parentID` is the session whose tabs it is in.
  case subagent(parentID: String, childID: String)
  /// A web page; the browser host keeps the page under `browserID`.
  case browser(browserID: UUID)
  /// The page an agent drives for a session, read-only.
  case agentBrowser(sessionID: String)
  /// A browser on the agent's machine, streamed as video; `tabID` is the host's tab.
  case remoteBrowser(sessionID: String, tabID: String)

  /// The session the tab belongs to.
  public var sessionID: String? {
    switch self {
    case .chat(let id), .harness(let id), .agentBrowser(let id): id
    case .terminal(let id, _), .sideChat(let id, _), .remoteBrowser(let id, _),
      .pullRequest(let id, _, _):
      id
    case .sideChatSession(let id, _), .subagent(let id, _): id
    case .newTab, .newSession, .nestedSession, .inbox, .canvas, .automations, .workflows, .usage,
      .extensionPage, .project, .grid, .browser:
      nil
    }
  }

  /// The session whose conversation the tab shows: a chat's own, a side chat's or a sub-agent's.
  public var conversationID: String? {
    switch self {
    case .chat(let id): id
    case .sideChatSession(_, let childID): childID
    case .subagent(_, let childID): childID
    case .newTab, .newSession, .nestedSession, .inbox, .canvas, .automations, .workflows, .usage,
      .extensionPage, .project, .grid, .terminal, .harness, .sideChat, .browser, .agentBrowser,
      .remoteBrowser, .pullRequest:
      nil
    }
  }

  /// The session a window of its own can show in place of the tab: a sub-agent's. Every other
  /// tab (a terminal, a page, a side chat) shows only with the session whose tabs it is in.
  public var ownWindowSessionID: String? {
    if case .subagent(_, let childID) = self { return childID }
    return nil
  }

  /// The strip's kind.
  public var kind: TabKind {
    switch self {
    case .newTab: .newTab
    case .newSession, .nestedSession: .newSession
    case .inbox: .inbox
    case .canvas: .canvas
    case .automations: .automations
    case .workflows: .workflows
    case .usage: .usage
    case .extensionPage: .extensionPage
    case .grid: .grid
    case .project: .project
    case .chat, .subagent: .chat
    case .terminal: .terminal
    case .harness: .agentTerminal
    case .sideChat, .sideChatSession: .sideChat
    case .browser: .browser
    case .agentBrowser: .agentBrowser
    case .remoteBrowser: .remoteBrowser
    case .pullRequest: .pullRequest
    }
  }

  /// Whether opening this content again focuses the tab that already shows it (one chat tab
  /// per session, one tab per terminal) rather than adding a tab.
  public var focusesExisting: Bool {
    switch self {
    case .newTab, .newSession, .nestedSession, .browser: false
    case .inbox, .canvas, .automations, .workflows, .usage, .extensionPage, .project, .grid, .chat,
      .terminal, .harness, .sideChat, .subagent, .agentBrowser, .remoteBrowser, .pullRequest:
      true
    // Every new side chat is a tab of its own until it has a session.
    case .sideChatSession(_, let childID): childID != nil
    }
  }

  var discoverableChildID: String? {
    switch self {
    case .sideChatSession(_, let id): id
    case .subagent(_, let id): id
    default: nil
    }
  }

  /// The sessions a built tab keeps open: its session's, and a side chat's or sub-agent's own.
  public var openSessionIDs: [String] {
    switch self {
    case .sideChatSession(let parentID, let childID):
      [parentID] + (childID.map { [$0] } ?? [])
    case .subagent(let parentID, let childID):
      [parentID, childID]
    default:
      sessionID.map { [$0] } ?? []
    }
  }

  /// The sidebar row that shows this content, when there is one.
  public var destination: SidebarDestination? {
    switch self {
    case .chat(let id): .session(id)
    case .newSession: .newSession
    case .nestedSession(let sourceID): .nestedSession(sourceID: sourceID)
    case .inbox: .inbox
    case .canvas: .canvas
    case .automations: .automations
    case .workflows: .workflows
    case .usage: .usage
    case .extensionPage(let extensionID, let route):
      .extensionPage(extensionID: extensionID, route: route)
    case .grid(let id): .grid(id)
    case .project(let id): .project(id)
    case .newTab, .terminal, .harness, .sideChat, .sideChatSession, .subagent, .browser,
      .agentBrowser, .remoteBrowser, .pullRequest:
      nil
    }
  }

  /// The content a sidebar row opens.
  /// - Parameter destination: The row.
  public init(_ destination: SidebarDestination) {
    self = destination.tabContent
  }
}

extension SidebarDestination {
  fileprivate nonisolated var tabContent: AppTabContent {
    switch self {
    case .session(let id): .chat(sessionID: id)
    case .grid(let id): .grid(id: id)
    case .newSession: .newSession
    case .nestedSession(let sourceID): .nestedSession(sourceID: sourceID)
    case .inbox: .inbox
    case .canvas: .canvas
    case .automations: .automations
    case .workflows: .workflows
    case .usage: .usage
    case .extensionPage(let extensionID, let route):
      .extensionPage(extensionID: extensionID, route: route)
    case .project(let id): .project(folderID: id)
    }
  }
}

/// One tab of a window: what it shows, whether it is pinned, and what is needed to show it
/// again after a relaunch before its content is built (lazy restore).
nonisolated public struct AppTab: Hashable, Sendable, Codable, Identifiable {
  /// Stable id, kept across relaunches and windows.
  public var id: String
  /// What it shows.
  public var content: AppTabContent
  /// Pinned tabs come first and are icon-only.
  public var isPinned: Bool
  /// The last title shown, for the strip before the content is built.
  public var title: String?
  /// The browser host's opaque restore state for browser tabs; a remote browser tab's
  /// `RemoteBrowserTabRecord` (last URL and profile).
  public var browserState: Data?

  /// The nested conversation that opened this browser link in its parent's strip.
  public var browserLinkSessionID: String?

  /// Creates a tab.
  /// - Parameters:
  ///   - id: Tab id; a fresh one by default.
  ///   - content: What it shows.
  ///   - isPinned: Pinned.
  ///   - title: Last title.
  ///   - browserState: Browser restore state.
  public init(
    id: String = UUID().uuidString, content: AppTabContent, isPinned: Bool = false,
    title: String? = nil, browserState: Data? = nil
  ) {
    self.id = id
    self.content = content
    self.isPinned = isPinned
    self.title = title
    self.browserState = browserState
  }
}

/// A window's tabs as they are saved: order, pinning, selection, the closed-tab stack and the
/// split view.
nonisolated public struct TabWindowSnapshot: Hashable, Sendable, Codable {
  /// Tabs in strip order, pinned first.
  public var tabs: [AppTab]
  /// The selected tab (the focused pane's, when split).
  public var selectedID: String?
  /// Closed tabs, oldest first; Reopen Closed Tab takes the last.
  public var closed: [AppTab]
  /// Side chats explicitly dismissed here, including those no longer in the reopen history.
  public var dismissedSideChats: Set<String>
  /// The split view, when the window has two panes.
  public var split: TabSplitSnapshot?
  /// Visible tabs in a recursively divided workspace.
  public var layout: PaneLayout<String>?

  /// The arrangement to restore when switching split modes.
  var alternatePanes: SavedTabPanes?

  /// Restores saved tabs, including snapshots written before dismissed side chats were recorded.
  /// - Parameter decoder: The saved tab state.
  /// - Throws: A decoding error if the snapshot cannot be read.
  public init(from decoder: any Decoder) throws {
    self = try LenientSnapshot.decode(from: decoder).0
  }

  /// Creates a snapshot.
  /// - Parameters:
  ///   - tabs: Tabs.
  ///   - selectedID: Selected tab.
  ///   - closed: Closed tabs.
  ///   - split: The two-pane view.
  ///   - layout: Visible tabs in a recursively divided workspace.
  ///   - dismissedSideChats: Side chats closed on this device.
  public init(
    tabs: [AppTab] = [], selectedID: String? = nil, closed: [AppTab] = [],
    split: TabSplitSnapshot? = nil, layout: PaneLayout<String>? = nil,
    dismissedSideChats: Set<String> = []
  ) {
    self.tabs = tabs
    self.selectedID = selectedID
    self.closed = closed
    self.dismissedSideChats = dismissedSideChats
    self.split = split
    self.layout = layout
  }
}

// MARK: - Page History

/// A window's Back and Forward over the pages it showed (the web's browser history across its
/// routes): showing a page records the one it leaves and drops what was ahead; Back and Forward
/// step through them without recording.
public struct PageHistory: Hashable, Sendable {
  /// The most pages kept behind or ahead of the shown one.
  public static let limit = 50

  /// The pages behind the shown one, the oldest first.
  public private(set) var back: [SidebarDestination] = []
  /// The pages ahead of the shown one, the nearest last.
  public private(set) var forward: [SidebarDestination] = []

  /// An empty history.
  public init() {}

  /// Back has a page to go to.
  public var canGoBack: Bool { !back.isEmpty }
  /// Forward has a page to go to.
  public var canGoForward: Bool { !forward.isEmpty }

  /// Records `left` as the page before a newly shown one; what was ahead is gone.
  /// - Parameter left: The page the window leaves.
  public mutating func leave(_ left: SidebarDestination) {
    if back.last != left { back.append(left) }
    if back.count > Self.limit { back.removeFirst(back.count - Self.limit) }
    forward.removeAll()
  }

  /// Steps back from `current`, which goes ahead.
  /// - Parameter current: The shown page, if any.
  /// - Returns: The page to show; `nil` when there is none.
  public mutating func goBack(from current: SidebarDestination?) -> SidebarDestination? {
    guard let target = back.popLast() else { return nil }
    if let current { forward.append(current) }
    return target
  }

  /// Steps forward from `current`, which goes behind.
  /// - Parameter current: The shown page, if any.
  /// - Returns: The page to show; `nil` when there is none.
  public mutating func goForward(from current: SidebarDestination?) -> SidebarDestination? {
    guard let target = forward.popLast() else { return nil }
    if let current { back.append(current) }
    return target
  }

  /// Forgets pages of sessions that left (archived or deleted), and the repeats that leaves
  /// side by side.
  /// - Parameters:
  ///   - sessionIDs: The sessions.
  ///   - grids: Saved grids that were removed.
  public mutating func remove(sessions sessionIDs: Set<String>, grids: Set<String> = []) {
    let gone = { (page: SidebarDestination) in
      if case .grid(let id) = page { return grids.contains(id) }
      return page.sessionID.map(sessionIDs.contains) ?? false
    }
    back = Self.collapsed(back.filter { !gone($0) })
    forward = Self.collapsed(forward.filter { !gone($0) })
  }

  private static func collapsed(_ pages: [SidebarDestination]) -> [SidebarDestination] {
    pages.reduce(into: []) { kept, page in
      if kept.last != page { kept.append(page) }
    }
  }
}

// MARK: - Browser Tab Hosting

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
