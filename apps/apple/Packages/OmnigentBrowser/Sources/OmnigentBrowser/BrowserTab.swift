public import CoreGraphics
internal import Darwin
public import Foundation
public import Observation

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

#if os(macOS)
  /// The native view type engines render into.
  public typealias BrowserPlatformView = NSView
#else
  /// The native view type engines render into.
  public typealias BrowserPlatformView = UIView
#endif

/// Observable navigation state of one tab. Engines write it (setters are `package` so engine
/// targets in this package can); UI reads it.
@Observable
public final class BrowserTabState {
  /// Current main-frame URL.
  public package(set) var url: URL?
  /// Current document title, empty when unknown.
  public package(set) var title = ""
  /// Whether a main-frame load is in flight.
  public package(set) var isLoading = false
  /// Load progress in `0...1`.
  public package(set) var estimatedProgress: Double = 0
  /// Whether history has a previous entry.
  public package(set) var canGoBack = false
  /// Whether history has a next entry.
  public package(set) var canGoForward = false
  /// Most recent failure, cleared when a new navigation starts.
  public package(set) var lastError: BrowserError?
  /// Whether the tab has been closed. A closed tab ignores further commands.
  public package(set) var isClosed = false
  /// Prompts the page is waiting on, oldest first.
  public package(set) var pendingPrompts: [BrowserPrompt] = []
  /// The most recent window the popup policy stopped, for a "popup blocked" notice.
  public package(set) var lastBlockedPopup: BrowserBlockedPopup?
  /// The page's best icon URL, when the engine knows it.
  public package(set) var faviconURL: URL?
  /// Whether the page is playing media with sound (muted or not).
  public package(set) var isAudible = false
  /// Whether the tab's audio is muted.
  public package(set) var isMuted = false
  /// Page zoom; 1 is 100%.
  public package(set) var zoomFactor: Double = 1

  /// Creates empty state.
  public init() {}

  /// Adds a prompt to the queue.
  package func enqueue(_ prompt: BrowserPrompt) {
    pendingPrompts.append(prompt)
  }

  /// Removes a finished or withdrawn prompt.
  package func remove(_ prompt: BrowserPromptBase) {
    pendingPrompts.removeAll { $0.base === prompt }
  }

  /// Clears the blocked-popup notice.
  public func dismissBlockedPopup() {
    lastBlockedPopup = nil
  }

  /// Records an error for the UI's banner.
  package func report(_ error: BrowserError) {
    lastError = error
  }
}

/// Result of a find-in-page request.
nonisolated public struct BrowserFindResult: Hashable, Sendable {
  /// Whether at least one match exists.
  public let matchFound: Bool
  /// Total matches, when the engine reports it.
  public let matchCount: Int?
  /// One-based index of the highlighted match, when the engine reports it.
  public let activeMatch: Int?

  /// Creates a result.
  public init(matchFound: Bool, matchCount: Int?, activeMatch: Int?) {
    self.matchFound = matchFound
    self.matchCount = matchCount
    self.activeMatch = activeMatch
  }
}

/// One browsing context hosted by a specific engine.
public protocol BrowserTab: AnyObject {
  /// The engine rendering this tab.
  var engineKind: BrowserEngineKind { get }
  /// The storage profile this tab uses.
  var profile: BrowserProfile { get }
  /// Observable navigation state.
  var state: BrowserTabState { get }
  /// The native view to embed. Each tab owns exactly one.
  var platformView: BrowserPlatformView { get }
  /// The view that takes typing for the page: `platformView`, or the view inside it that does.
  var keyboardView: BrowserPlatformView { get }

  /// Starts a main-frame navigation.
  func load(_ url: URL)
  /// Navigates back in history if possible.
  func goBack()
  /// Navigates forward in history if possible.
  func goForward()
  /// Reloads the current page.
  func reload()
  /// Reloads; `ignoringCache` revalidates every resource (hard reload).
  func reload(ignoringCache: Bool)
  /// Stops the current load.
  func stopLoading()
  /// Evaluates a script in the main frame and returns its completion value. Promises are not
  /// awaited.
  func evaluateJavaScript(_ script: String) async throws(BrowserError) -> BrowserScriptValue
  /// Evaluates a script in the main frame in a world of its own, where the page's scripts can
  /// neither see its globals nor change the built-ins it calls. Engines without one evaluate in
  /// the page's world (see `evaluatesInIsolatedWorld`).
  func evaluateIsolatedJavaScript(_ script: String) async throws(BrowserError)
    -> BrowserScriptValue
  /// Whether `evaluateIsolatedJavaScript` runs apart from the page's scripts.
  var evaluatesInIsolatedWorld: Bool { get }
  /// Captures the visible page as PNG data.
  func takeSnapshotPNG() async throws(BrowserError) -> Data
  /// Highlights the next match for `text`.
  func find(_ text: String, forward: Bool, caseSensitive: Bool) async throws(BrowserError)
    -> BrowserFindResult
  /// Clears find-in-page highlights.
  func stopFinding()
  /// Opens the engine's web inspector.
  func showDevTools() throws(BrowserError)
  /// Sets the page zoom (1 is 100%); `state.zoomFactor` follows.
  func setZoomFactor(_ factor: Double)
  /// Mutes or unmutes the tab; `state.isMuted` follows.
  func setAudioMuted(_ muted: Bool)
  /// The back/forward list, for session restore.
  var navigationHistory: BrowserNavigationHistory { get }
  /// Opaque engine state that restores history more completely (WebKit's `interactionState`);
  /// nil when the engine has none.
  var engineRestoreData: Data? { get }
  /// Applies `engineRestoreData` from an earlier tab of the same engine, before anything loads.
  /// Returns false when the engine cannot use the data; the caller then restores the history
  /// itself.
  func restoreEngineState(_ data: Data) -> Bool
  /// Shows the print panel for the page.
  func printPage() async throws(BrowserError)
  /// A URL showing the page's source, for a new tab.
  func viewSourceURL() async throws(BrowserError) -> URL
  /// Tears down the engine view. Idempotent.
  func close()

  /// Receives prompts, popups and downloads. Without one, prompts are denied and reported in
  /// `state.lastError`. Engines hold it weakly.
  var delegate: (any BrowserTabDelegate)? { get set }
  /// Which page-opened windows are allowed.
  var popupPolicy: BrowserPopupPolicy { get set }
  /// Where the tab may navigate. Nil allows everything. Set before the first load to cover it.
  var urlPolicy: (any BrowserURLPolicy)? { get set }
  /// Input for agents, kept apart from user input.
  var agentInput: any BrowserAgentInput { get }
}

extension BrowserTab {
  /// Engines whose `platformView` takes typing itself need no view of their own for it.
  public var keyboardView: BrowserPlatformView { platformView }

  /// Engines without an isolated world run the script in the page's.
  public func evaluateIsolatedJavaScript(_ script: String) async throws(BrowserError)
    -> BrowserScriptValue
  {
    try await evaluateJavaScript(script)
  }

  /// Engines without an isolated world share the page's.
  public var evaluatesInIsolatedWorld: Bool { false }
}

/// Receives the browser UI a tab's page asks for, from any engine. `BrowserPromptPresenter` is
/// the app's implementation; `AgentBrowserController` installs its own for agent tabs.
public protocol BrowserTabDelegate: AnyObject {
  /// The page needs an answer. The prompt also sits in `tab.state.pendingPrompts` until it is
  /// answered or withdrawn.
  func tab(_ tab: any BrowserTab, didRequest prompt: BrowserPrompt)
  /// The engine withdrew a prompt (the page navigated, the tab closed). Dismiss its UI.
  func tab(_ tab: any BrowserTab, didCancel prompt: BrowserPrompt)
  /// The page opened a new tab or window that keeps an opener relationship. Show it or close it.
  func tab(_ tab: any BrowserTab, didOpen popup: BrowserPopup)
  /// The popup policy stopped a window the page tried to open.
  func tab(_ tab: any BrowserTab, didBlock popup: BrowserBlockedPopup)
  /// A download started after its prompt was answered.
  func tab(_ tab: any BrowserTab, didStart download: BrowserDownload)
  /// Items the app adds to a page's context menu. Engines with fully native menus (WebKit) do
  /// not ask.
  func tab(_ tab: any BrowserTab, contextMenuItemsFor context: BrowserContextMenuContext)
    -> [BrowserContextMenuItem]
}

extension BrowserTabDelegate {
  /// No extra items by default.
  public func tab(_ tab: any BrowserTab, contextMenuItemsFor context: BrowserContextMenuContext)
    -> [BrowserContextMenuItem]
  {
    []
  }
}

/// What was under the pointer when a context menu opened.
nonisolated public struct BrowserContextMenuContext: Sendable, Hashable {
  /// The link, if any.
  public let linkURL: URL?
  /// The selected text.
  public let selectionText: String
  /// Whether the target is editable.
  public let isEditable: Bool

  /// Creates a context.
  public init(linkURL: URL?, selectionText: String, isEditable: Bool) {
    self.linkURL = linkURL
    self.selectionText = selectionText
    self.isEditable = isEditable
  }
}

/// A context menu item the app adds.
public struct BrowserContextMenuItem {
  /// The label.
  public let title: String
  /// Runs when chosen.
  public let action: () -> Void

  /// Creates an item.
  public init(title: String, action: @escaping () -> Void) {
    self.title = title
    self.action = action
  }
}

/// Where a page asked a new tab or window to open.
nonisolated public enum BrowserPopupDisposition: String, Sendable, Hashable {
  /// A foreground tab.
  case foregroundTab
  /// A background tab.
  case backgroundTab
  /// A popup window with its own size.
  case popup
  /// A new window.
  case window

  /// Whether the app should give it a window rather than a tab.
  public var wantsWindow: Bool { self == .popup || self == .window }
}

/// Which page-opened windows a tab allows. Engines enforce it synchronously.
nonisolated public enum BrowserPopupPolicy: String, Sendable, Hashable, CaseIterable {
  /// Every window.open opens.
  case allow
  /// Only opens after a user gesture (click, key press). The default.
  case requireUserGesture
  /// Nothing opens; each attempt is reported.
  case block
}

/// A tab a page opened. It shares the opener's profile; `window.opener` works when the engine
/// created it for window.open or target=_blank.
public struct BrowserPopup {
  /// The new tab.
  public let tab: any BrowserTab
  /// The tab that opened it.
  public let opener: any BrowserTab
  /// The URL it loads.
  public let targetURL: URL?
  /// Where the page wanted it.
  public let disposition: BrowserPopupDisposition
  /// The size the page asked for, in points.
  public let requestedSize: CGSize?

  /// Creates a popup.
  public init(
    tab: any BrowserTab, opener: any BrowserTab, targetURL: URL?,
    disposition: BrowserPopupDisposition, requestedSize: CGSize?
  ) {
    self.tab = tab
    self.opener = opener
    self.targetURL = targetURL
    self.disposition = disposition
    self.requestedSize = requestedSize
  }
}

/// A window the popup policy stopped.
nonisolated public struct BrowserBlockedPopup: Sendable, Hashable, Identifiable {
  /// Identity.
  public let id: UUID
  /// The URL the page tried to open.
  public let url: URL?
  /// Why it was blocked.
  public let reason: String

  /// Creates a record.
  public init(url: URL?, reason: String) {
    id = UUID()
    self.url = url
    self.reason = reason
  }
}

/// Mouse buttons available to trusted page input.
nonisolated public enum BrowserAgentButton: String, Hashable, Sendable {
  case left, middle, right
}

extension BrowserAgentInput {
  /// Engines without DevTools have nothing to hold: no CDP agent can reach their pages.
  public func holdForAgent(_ held: Bool) {}

  /// Engines without DevTools have no target id.
  public func devToolsTargetID() throws(BrowserError) -> String? { nil }

  /// Secondary buttons, hover and drag require a renderer-direct engine.
  public func click(at point: CGPoint, button: BrowserAgentButton, count: Int)
    async throws(BrowserError)
  {
    guard button == .left else { throw .agentActionFailed("This engine cannot click that button.") }
    try await click(at: point, clickCount: count)
  }
  /// Refuses hover when the engine lacks trusted pointer movement.
  public func hover(at point: CGPoint) throws(BrowserError) {
    throw .agentActionFailed("This engine cannot hover with trusted input.")
  }
  /// Refuses drag when the engine lacks trusted pointer movement.
  public func drag(from start: CGPoint, to end: CGPoint, remeasure: () async throws -> CGPoint)
    throws(BrowserError) -> Bool
  {
    throw .agentActionFailed("This engine cannot drag with trusted input.")
  }
}

/// Input an agent sends to a tab's page. It never reaches the app's menus, responders or
/// browser UI. On Chromium it goes straight to the page's renderer (`WebContentRenderer`'s
/// agent path, tagged agent-originated on the wire); on WebKit it is dispatched as DOM events
/// from script, which pages can tell apart from user input (`isTrusted` is false).
public protocol BrowserAgentInput: AnyObject {
  /// Whether input reaches the renderer as trusted input events (Chromium).
  var isRendererDirect: Bool { get }
  /// Whether the page needs its view in a window to render and take input. WebKit does; the
  /// out-of-process Chromium page renders on its own.
  var needsHostWindow: Bool { get }
  /// Makes the tab an agent page: it renders at `viewport` (points) and takes input while no
  /// app window shows it.
  func prepareForAgent(viewport: CGSize)
  /// Keeps a user's tab rendering, running timers and taking input while it is hidden (another
  /// tab, another session's tabs, a minimized or background window), at its own size, while an
  /// agent drives it over DevTools. Releasing returns it to its on-screen visibility.
  func holdForAgent(_ held: Bool)
  /// The page's Chrome DevTools target id, which an agent's CDP connection addresses it by;
  /// `nil` on engines without DevTools.
  func devToolsTargetID() async throws(BrowserError) -> String?
  /// Clicks at `point` in page coordinates (CSS pixels from the viewport's top-left).
  func click(at point: CGPoint, clickCount: Int) async throws(BrowserError)
  /// Clicks a page with the requested button and click count.
  func click(at point: CGPoint, button: BrowserAgentButton, count: Int) async throws(BrowserError)
  /// Moves the renderer's pointer over a page element.
  func hover(at point: CGPoint) async throws(BrowserError)
  /// Drags within one renderer without moving the system pointer.
  func drag(from start: CGPoint, to end: CGPoint, remeasure: () async throws -> CGPoint)
    async throws(BrowserError) -> Bool
  /// Scrolls by `deltaX`/`deltaY` CSS pixels at `point`; positive `deltaY` scrolls down.
  func scroll(at point: CGPoint, deltaX: Double, deltaY: Double) async throws(BrowserError)
  /// Inserts text into the focused element as one input event.
  func insertText(_ text: String) async throws(BrowserError)
  /// Presses and releases a key.
  func press(_ key: BrowserAgentKey, modifiers: BrowserAgentModifiers) async throws(BrowserError)
}

/// Keys an agent can press.
nonisolated public enum BrowserAgentKey: Sendable, Hashable {
  /// Return.
  case enter
  /// Tab.
  case tab
  /// Escape.
  case escape
  /// Delete backward.
  case backspace
  /// Forward delete.
  case delete
  /// Arrow left.
  case arrowLeft
  /// Arrow right.
  case arrowRight
  /// Arrow up.
  case arrowUp
  /// Arrow down.
  case arrowDown
  /// Home.
  case home
  /// End.
  case end
  /// Page up.
  case pageUp
  /// Page down.
  case pageDown
  /// A printable character.
  case character(Character)

  private static let named: [String: Self] = [
    "enter": .enter, "return": .enter, "tab": .tab, "escape": .escape, "esc": .escape,
    "backspace": .backspace, "delete": .delete, "arrowleft": .arrowLeft,
    "arrowright": .arrowRight, "arrowup": .arrowUp, "arrowdown": .arrowDown, "home": .home,
    "end": .end, "pageup": .pageUp, "pagedown": .pageDown, "space": .character(" "),
  ]

  /// Parses a DOM `KeyboardEvent.key`-style name ("Enter", "ArrowDown", "a").
  public init?(name: String) {
    if let key = Self.named[name.lowercased()] {
      self = key
    } else if name.count == 1, let character = name.first {
      self = .character(character)
    } else {
      return nil
    }
  }

  /// The DOM `key` value.
  public var domKey: String {
    switch self {
    case .enter: "Enter"
    case .tab: "Tab"
    case .escape: "Escape"
    case .backspace: "Backspace"
    case .delete: "Delete"
    case .arrowLeft: "ArrowLeft"
    case .arrowRight: "ArrowRight"
    case .arrowUp: "ArrowUp"
    case .arrowDown: "ArrowDown"
    case .home: "Home"
    case .end: "End"
    case .pageUp: "PageUp"
    case .pageDown: "PageDown"
    case .character(let character): String(character)
    }
  }
}

/// Modifier keys held during an agent key press.
nonisolated public struct BrowserAgentModifiers: OptionSet, Sendable, Hashable {
  /// Raw bits.
  public let rawValue: Int
  /// Creates modifiers from raw bits.
  public init(rawValue: Int) { self.rawValue = rawValue }

  /// Shift.
  public static let shift = Self(rawValue: 1 << 0)
  /// Control.
  public static let control = Self(rawValue: 1 << 1)
  /// Option (Alt).
  public static let option = Self(rawValue: 1 << 2)
  /// Command (Meta).
  public static let command = Self(rawValue: 1 << 3)

  /// Parses names such as "Shift", "Control", "Alt", "Meta". Unknown names return nil.
  public init?(names: [String]) {
    var result: Self = []
    for name in names {
      switch name.lowercased() {
      case "shift": result.insert(.shift)
      case "control", "ctrl": result.insert(.control)
      case "alt", "option": result.insert(.option)
      case "meta", "command", "cmd": result.insert(.command)
      default: return nil
      }
    }
    self = result
  }
}

/// A URL policy hook for tabs, used by `AgentBrowserController`: where an agent may navigate.
///
/// Engines enforce `rules` for every navigation in the tab, including redirects and navigations
/// the page starts (Chromium in the web host's `OnBeforeBrowse`, WebKit in
/// `decidePolicyFor navigationAction`). `evaluate(_:)` is the final word for navigations the
/// agent requests and, on WebKit, for every navigation; override it for checks rules cannot
/// express. See OmnigentWebLayer/DESIGN.md, "Agent browser actions".
nonisolated public protocol BrowserURLPolicy: Sendable {
  /// Declarative rules the engine enforces itself.
  var rules: BrowserURLRules { get }
  /// Whether `url` may load.
  func evaluate(_ url: URL) -> BrowserURLDecision
}

nonisolated extension BrowserURLPolicy {
  /// The rules' decision.
  public func evaluate(_ url: URL) -> BrowserURLDecision {
    rules.evaluate(url)
  }
}

/// A policy decision.
nonisolated public enum BrowserURLDecision: Sendable, Hashable {
  /// The URL may load.
  case allow
  /// The URL may not load, and why.
  case deny(String)
}

/// Allow and deny lists plus scheme and address checks. Matches the web host's
/// `NavigationRules` (WebHost/Sources/OWLNavigationRules.mm) rule for rule:
/// - `about:blank` and `about:srcdoc` always load.
/// - The scheme must be in `schemes` (when not empty).
/// - A host on `deny` is blocked; a pattern matches the host and its subdomains.
/// - Loopback hosts are blocked when `blockPrivateAddresses` is set and `allowLoopback` is not.
/// - Other IP literals outside public unicast space are blocked when `blockPrivateAddresses` is
///   set. Names are not resolved.
/// - When `allow` is not empty, the host must match it (loopback passes with `allowLoopback`).
nonisolated public struct BrowserURLRules: BrowserURLPolicy, Codable, Hashable {
  /// Allowed schemes, lowercase.
  public var schemes: [String]
  /// Allowed host patterns; empty allows every host the other rules allow.
  public var allow: [String]
  /// Blocked host patterns. Deny wins over allow.
  public var deny: [String]
  /// Blocks private, link-local, loopback and reserved IP literals.
  public var blockPrivateAddresses: Bool
  /// Allows localhost and loopback addresses despite `blockPrivateAddresses` and `allow`.
  public var allowLoopback: Bool

  /// Creates rules. The defaults suit agents: web schemes only, no private addresses.
  public init(
    schemes: [String] = ["http", "https"], allow: [String] = [], deny: [String] = [],
    blockPrivateAddresses: Bool = true, allowLoopback: Bool = false
  ) {
    self.schemes = schemes.map { $0.lowercased() }
    self.allow = allow
    self.deny = deny
    self.blockPrivateAddresses = blockPrivateAddresses
    self.allowLoopback = allowLoopback
  }

  /// Rules that allow everything.
  public static let unrestricted = Self(schemes: [], blockPrivateAddresses: false)

  /// Itself.
  public var rules: Self { self }

  /// See the type documentation for the order of checks.
  public func evaluate(_ url: URL) -> BrowserURLDecision {
    let text = url.absoluteString
    if text == "about:blank" || text == "about:srcdoc" {
      return .allow
    }
    let scheme = url.scheme?.lowercased() ?? ""
    if !schemes.isEmpty, !schemes.contains(scheme) {
      return .deny("The scheme \"\(scheme)\" is not allowed.")
    }
    let host = Self.unbracketed(url.host(percentEncoded: false)?.lowercased() ?? "")
    if deny.contains(where: { Self.host(host, matches: $0) }) {
      return .deny("The host \(host) is on the deny list.")
    }
    let loopback = Self.isLoopback(host)
    if loopback, !allowLoopback, blockPrivateAddresses {
      return .deny("Loopback hosts are not allowed.")
    }
    if !loopback, blockPrivateAddresses, Self.isPrivateAddressLiteral(host) {
      return .deny("The private address \(host) is not allowed.")
    }
    if !allow.isEmpty, !allow.contains(where: { Self.host(host, matches: $0) }),
      !(loopback && allowLoopback)
    {
      return .deny("The host \(host) is not on the allow list.")
    }
    return .allow
  }

  /// Whether `host` is `pattern` or one of its subdomains. A leading "*." or "." is ignored.
  public static func host(_ host: String, matches pattern: String) -> Bool {
    var normalized = pattern.lowercased()
    if normalized.hasPrefix("*.") {
      normalized.removeFirst(2)
    } else if normalized.hasPrefix(".") {
      normalized.removeFirst()
    }
    guard !normalized.isEmpty else { return false }
    let lower = host.lowercased()
    return lower == normalized || lower.hasSuffix("." + normalized)
  }

  /// "localhost", its subdomains, 127.0.0.0/8 and ::1.
  public static func isLoopback(_ host: String) -> Bool {
    let lower = unbracketed(host.lowercased())
    if lower == "localhost" || lower.hasSuffix(".localhost") {
      return true
    }
    let octets = ipv4(lower)
    if !octets.isEmpty {
      return octets[0] == 127
    }
    let bytes = ipv6(lower)
    return !bytes.isEmpty && bytes.dropLast().allSatisfy { $0 == 0 } && bytes[15] == 1
  }

  /// IP literals outside public unicast space.
  public static func isPrivateAddressLiteral(_ host: String) -> Bool {
    let lower = unbracketed(host.lowercased())
    let octets = ipv4(lower)
    if !octets.isEmpty {
      return isPrivate(octets)
    }
    let bytes = ipv6(lower)
    guard !bytes.isEmpty else { return false }
    if bytes[0..<10].allSatisfy({ $0 == 0 }), bytes[10] == 0xFF, bytes[11] == 0xFF {
      return isPrivate(Array(bytes[12..<16]))
    }
    if bytes[0] & 0xE0 != 0x20 {
      return true  // Only 2000::/3 is global unicast.
    }
    return bytes[0] == 0x20 && bytes[1] == 0x01 && bytes[2] == 0x0D && bytes[3] == 0xB8
  }

  private static func isPrivate(_ octets: [UInt8]) -> Bool {
    let (first, second, third) = (octets[0], octets[1], octets[2])
    switch (first, second) {
    case (0, _), (10, _), (127, _), (169, 254), (192, 168): return true
    case (100, 64...127), (172, 16...31), (198, 18...19): return true
    default: break
    }
    if (first, second) == (192, 0), third == 0 || third == 2 { return true }
    if (first, second, third) == (198, 51, 100) || (first, second, third) == (203, 0, 113) {
      return true
    }
    return first >= 224
  }

  private static func unbracketed(_ host: String) -> String {
    host.hasPrefix("[") && host.hasSuffix("]") ? String(host.dropFirst().dropLast()) : host
  }

  /// The address bytes, or empty when `host` is not an IPv4 literal.
  private static func ipv4(_ host: String) -> [UInt8] {
    var address = in_addr()
    guard inet_pton(AF_INET, host, &address) == 1 else { return [] }
    return withUnsafeBytes(of: address.s_addr) { Array($0) }
  }

  /// The address bytes, or empty when `host` is not an IPv6 literal.
  private static func ipv6(_ host: String) -> [UInt8] {
    var address = in6_addr()
    guard inet_pton(AF_INET6, host, &address) == 1 else { return [] }
    return withUnsafeBytes(of: address) { Array($0) }
  }
}
