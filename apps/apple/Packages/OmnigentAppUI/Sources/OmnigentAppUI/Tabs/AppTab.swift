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
  case newTab
  case newSession
  case nestedSession(sourceID: String)
  case inbox
  case canvas
  case automations
  case workflows
  case usage
  case extensionPage(extensionID: String, route: String)
  case project(folderID: String)
  case grid(id: String)
  case chat(sessionID: String)
  case pullRequest(sessionID: String, url: String?, commit: String? = nil)
  case terminal(sessionID: String, terminalID: String)
  case harness(sessionID: String)
  case sideChat(sessionID: String, rowID: String)
  case sideChatSession(parentID: String, childID: String?)
  case subagent(parentID: String, childID: String)
  case browser(browserID: UUID)
  case agentBrowser(sessionID: String)
  case remoteBrowser(sessionID: String, tabID: String)

  /// The session the tab belongs to.
  public var sessionID: String? {
    switch self {
    case .chat(let id), .harness(let id), .agentBrowser(let id), .terminal(let id, _),
      .sideChat(let id, _), .remoteBrowser(let id, _), .pullRequest(let id, _, _),
      .sideChatSession(let id, _), .subagent(let id, _):
      id
    default: nil
    }
  }

  /// The session whose conversation the tab shows: a chat's own, a side chat's or a sub-agent's.
  public var conversationID: String? {
    switch self {
    case .chat(let id): id
    case .sideChatSession(_, let childID): childID
    case .subagent(_, let childID): childID
    default: nil
    }
  }

  /// The session a window of its own can show in place of the tab.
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

  /// Whether opening this content again focuses the tab that already shows it.
  public var focusesExisting: Bool {
    switch self {
    case .newTab, .newSession, .nestedSession, .browser: false
    // Every new side chat is a tab of its own until it has a session.
    case .sideChatSession(_, let childID): childID != nil
    default: true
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
    case .sideChatSession(let parentID, let childID): [parentID] + (childID.map { [$0] } ?? [])
    case .subagent(let parentID, let childID): [parentID, childID]
    default: sessionID.map { [$0] } ?? []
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
    default: nil
    }
  }

  /// The content a sidebar row opens.
  public init(_ destination: SidebarDestination) {
    self =
      switch destination {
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

/// One tab of a window.
nonisolated public struct AppTab: Hashable, Sendable, Codable, Identifiable {
  /// Stable id, kept across relaunches and windows.
  public var id: String
  /// What it shows.
  public var content: AppTabContent
  /// Pinned tabs come first and are icon-only.
  public var isPinned: Bool
  /// The last title shown, for the strip before the content is built.
  public var title: String?
  /// The browser host's opaque restore state for browser tabs.
  public var browserState: Data?

  /// The nested conversation that opened this browser link in its parent's strip.
  public var browserLinkSessionID: String?

  /// Creates a tab.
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

/// A window's tabs as they are saved.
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

  var alternatePanes: SavedTabPanes?

  /// Restores saved tabs, including snapshots written before dismissed side chats were recorded.
  public init(from decoder: any Decoder) throws {
    self = try LenientSnapshot.decode(from: decoder).0
  }

  /// Creates a snapshot.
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

/// A window's Back and Forward over the pages it showed.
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
  public mutating func leave(_ left: SidebarDestination) {
    if back.last != left { back.append(left) }
    if back.count > Self.limit { back.removeFirst(back.count - Self.limit) }
    forward.removeAll()
  }

  /// Steps back from `current`, which goes ahead.
  public mutating func goBack(from current: SidebarDestination?) -> SidebarDestination? {
    guard let target = back.popLast() else { return nil }
    if let current { forward.append(current) }
    return target
  }

  /// Steps forward from `current`, which goes behind.
  public mutating func goForward(from current: SidebarDestination?) -> SidebarDestination? {
    guard let target = forward.popLast() else { return nil }
    if let current { back.append(current) }
    return target
  }

  /// Forgets pages of sessions that left, and the repeats that leaves side by side.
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
/// navigation bar: back to the session list and the tab overview.
public struct BrowserTabNavigation {
  /// Shows the session list.
  public var showSessions: @MainActor () -> Void
  /// The tab overview button, with the tab count.
  public var tabsButton: @MainActor (NativeViewContext) -> NativeView

  /// Creates the controls.
  public init(
    showSessions: @escaping @MainActor () -> Void,
    tabsButton: @escaping @MainActor (NativeViewContext) -> NativeView
  ) {
    self.showSessions = showSessions
    self.tabsButton = tabsButton
  }
}

/// The app's browser, for browser tabs.
@MainActor
public protocol BrowserTabHosting: AnyObject {
  func makePage(url: URL?) -> (id: UUID, state: Data?)

  func content(
    for id: UUID, restoring state: Data?, navigation: BrowserTabNavigation?,
    in context: NativeViewContext, onChange: @escaping @MainActor () -> Void
  ) -> NativeView

  func update(_ view: NativeView, in context: NativeViewContext)

  func status(of id: UUID) -> BrowserTabStatus?

  func reusableLinkURL(of id: UUID) -> URL?

  func snapshot(of id: UUID) throws -> Data?

  func close(_ id: UUID) throws -> Data?

  func agentContent(for sessionID: String, in context: NativeViewContext) -> NativeView?

  func attach(window: UUID, tabs: SessionTabGroups)

  func isPageShown(_ id: UUID, outside window: UUID) -> Bool

  func detach(window: UUID)

  func attachDesignRequests(window: UUID, outbox: DesignRequestOutbox)

  func canStep(_ id: UUID, by offset: Int) -> Bool

  func finishHandoff(on id: UUID)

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
