public import CoreGraphics
public import Foundation
public import OmnigentBrowser
public import OmnigentCoreFFI
public import OmnigentInput
import os

/// The core's modifier bits for remote input records (`MouseInput.modifiers`,
/// `KeyInput.modifiers`).
nonisolated public struct RemoteModifiers: OptionSet, Hashable, Sendable {
  /// The bits.
  public let rawValue: UInt32

  /// Creates modifiers.
  /// - Parameter rawValue: The bits.
  public init(rawValue: UInt32) {
    self.rawValue = rawValue
  }

  /// Shift.
  public static let shift = Self(rawValue: 1 << 0)
  /// Control.
  public static let control = Self(rawValue: 1 << 1)
  /// Option / Alt.
  public static let alt = Self(rawValue: 1 << 2)
  /// Command / Meta.
  public static let meta = Self(rawValue: 1 << 3)
  /// Caps Lock.
  public static let capsLock = Self(rawValue: 1 << 4)
  /// Num Lock.
  public static let numLock = Self(rawValue: 1 << 5)
  /// The left button is down.
  public static let leftButton = Self(rawValue: 1 << 6)
  /// The middle button is down.
  public static let middleButton = Self(rawValue: 1 << 7)
  /// The right button is down.
  public static let rightButton = Self(rawValue: 1 << 8)
}

extension ImeRange {
  /// The range of an `NSRange`, or `nil` for `NSNotFound`.
  /// - Parameter range: The range.
  nonisolated public init?(_ range: NSRange) {
    guard range.location != NSNotFound, range.location >= 0, range.length >= 0 else { return nil }
    self.init(start: UInt32(clamping: range.location), end: UInt32(clamping: NSMaxRange(range)))
  }
}

extension RemoteBrowserSnapshot {
  /// What a tab shows before the core reports anything: its saved URL and profile.
  /// - Parameters:
  ///   - url: The saved URL.
  ///   - profile: The saved profile.
  /// - Returns: An idle snapshot.
  nonisolated public static func initial(url: String, profile: String) -> Self {
    Self(
      chrome: nil, connection: .idle, mode: nil, profile: profile, hostVersion: nil,
      nav: RemoteBrowserNav(
        url: url, title: "", loading: false, progress: 1, canGoBack: false,
        canGoForward: false, faviconUrl: nil),
      control: nil, wantsControl: false,
      cursor: RemoteBrowserCursor(keyword: "default", custom: nil),
      textInput: RemoteBrowserTextInput(mode: .none, caret: nil), viewport: nil,
      viewportScope: .tab, mobile: .off, agentViewport: nil, selection: nil, scroll: nil,
      capabilities: RemoteBrowserCapabilities(
        viewportScope: false, mobileEmulation: false, edit: false, selection: false,
        scrollMetrics: false, touch: false),
      codecs: [], settings: nil, stats: nil, dialogs: [])
  }

  /// Whether the remote tab is gone.
  nonisolated public var isEnded: Bool {
    if case .closed = connection { return true }
    return false
  }
}

/// Commands shared by the AppKit and UIKit page menus.
struct ChromePageCommand {
  let title: String
  let symbol: String
  let action: ChromeBrowserAction
  var selected = false

  static func menu(_ chrome: ChromeBrowserState) -> [Self] {
    var items = chrome.pages.map { page in
      let name = page.title.trimmingCharacters(in: .whitespacesAndNewlines)
      let fallback = URL(string: page.url)?.host ?? "New Tab"
      return Self(
        title: String((name.isEmpty ? fallback : name).prefix(80)), symbol: "globe",
        action: .select(id: page.id), selected: page.id == chrome.selected)
    }
    if chrome.tabControls {
      items.append(Self(title: "New Chrome Tab", symbol: "plus", action: .new))
      if let id = chrome.selected {
        items.append(Self(title: "Close Chrome Tab", symbol: "xmark", action: .close(id: id)))
      }
    }
    return items
  }
}

/// A server's remote browsers: profiles, tab creation and the attach factory. The app uses the
/// core (``CoreRemoteBrowserConnector``); previews and tests use ``FixtureRemoteBrowser``.
nonisolated public protocol RemoteBrowserConnecting: AnyObject, Sendable {
  /// The agent machine's browser profiles for a session.
  /// - Parameter sessionID: The session.
  /// - Returns: The profiles.
  /// - Throws: `CoreError.RemoteBrowser`.
  func profiles(sessionID: String) async throws -> [RemoteBrowserProfile]
  /// Creates a remote tab.
  /// - Parameters:
  ///   - sessionID: The session.
  ///   - url: The first page, or the host's default.
  ///   - profile: The profile, or the default.
  /// - Returns: The tab.
  /// - Throws: `CoreError.RemoteBrowser`.
  func createTab(sessionID: String, url: String?, profile: String?) async throws
    -> RemoteBrowserTab
  /// Closes a remote tab; one that is already gone counts as closed.
  /// - Parameters:
  ///   - sessionID: The session.
  ///   - tabID: The tab.
  /// - Throws: `CoreError.RemoteBrowser`.
  func closeTab(sessionID: String, tabID: String) async throws
  /// Attaches to a tab; the driver is idle until `start()`.
  /// - Parameters:
  ///   - sessionID: The session.
  ///   - tabID: The tab.
  ///   - mode: View or control.
  ///   - hostID: The session's host, when it has one.
  ///   - listener: Receives the stream.
  /// - Returns: The driver.
  func attach(
    sessionID: String, tabID: String, mode: RemoteBrowserMode, hostID: String?,
    listener: any RemoteBrowserListener
  ) -> any RemoteBrowserDriverProtocol
}

/// The core's remote browser REST calls and attach factory.
public final class CoreRemoteBrowserConnector: RemoteBrowserConnecting {
  private let core: ClientCore
  private let sandbox: (any SandboxChromeTransport)?

  /// Wraps a connection's core.
  /// - Parameters:
  ///   - core: The core.
  ///   - sandbox: Optional private transport through the Mac.
  public nonisolated init(core: ClientCore, sandbox: (any SandboxChromeTransport)? = nil) {
    self.core = core
    self.sandbox = sandbox
  }

  /// The profiles.
  public nonisolated func profiles(sessionID: String) async throws -> [RemoteBrowserProfile] {
    try await core.listRemoteBrowserProfiles(sessionId: sessionID)
  }

  /// Creates a tab.
  public nonisolated func createTab(sessionID: String, url: String?, profile: String?)
    async throws -> RemoteBrowserTab
  {
    try await core.createRemoteBrowser(sessionId: sessionID, url: url, profile: profile)
  }

  /// Closes a tab.
  public nonisolated func closeTab(sessionID: String, tabID: String) async throws {
    // `false` means the host no longer had the tab, which is the goal.
    _ = try await core.deleteRemoteBrowser(sessionId: sessionID, tabId: tabID)
  }

  /// Attaches to a tab.
  public nonisolated func attach(
    sessionID: String, tabID: String, mode: RemoteBrowserMode, hostID: String?,
    listener: any RemoteBrowserListener
  ) -> any RemoteBrowserDriverProtocol {
    if tabID == RemoteBrowserTabs.sandboxTabID, let sandbox {
      return core.sandboxChromeAttach(sessionId: sessionID, transport: sandbox, listener: listener)
    }
    if tabID == RemoteBrowserTabs.chromeTabID {
      return core.chromeBrowserAttach(
        sessionId: sessionID, mode: mode, hostId: hostID, listener: listener)
    }
    return core.remoteBrowserAttach(
      sessionId: sessionID, tabId: tabID, mode: mode, hostId: hostID, listener: listener)
  }
}

extension CoreError {
  /// The message of a remote browser error, else the error's description.
  nonisolated var remoteBrowserMessage: String {
    if case .RemoteBrowser(.runnerUnavailable, _, false) = self {
      return "Can’t reach the browser’s host. Check that the host is online and try again."
    }
    if case .RemoteBrowser(_, let message, _) = self { return message }
    return String(describing: self)
  }
}

/// The remote tab's address pill display, shared with the local browser.
public typealias RemoteAddressDisplay = BrowserAddressDisplay

/// Safari's collapse on scroll for the remote tab's bars: scrolling the page down collapses the
/// address pill to the domain and hides the bottom toolbar; scrolling up or reaching the top
/// brings them back. Driven by the host's scroll reports, since the page is not a local scroll
/// view.
nonisolated public struct RemoteChromeCollapse: Hashable, Sendable {
  /// How far the page must move in one direction before the bars change, in CSS px.
  public static let threshold = 24.0
  /// The page must be scrolled at least this far before the bars collapse, in CSS px.
  public static let minimumOffset = 44.0

  /// Whether the bars are collapsed.
  public private(set) var isCollapsed = false
  /// The offset where the current movement started.
  private var anchor: Double?
  /// The layout viewport's height in the last report, to tell a resize from a scroll.
  private var viewportHeight: Double?

  /// Expanded.
  public init() {}

  /// Takes a scroll report.
  /// - Parameter metrics: The page's latest scroll metrics.
  /// - Returns: Whether `isCollapsed` changed.
  @discardableResult
  public mutating func scrolled(_ metrics: RemoteScrollMetrics) -> Bool {
    let resized = viewportHeight.map { abs($0 - metrics.viewportHeight) > 0.5 } ?? false
    viewportHeight = metrics.viewportHeight
    // A resize (the bars themselves, the keyboard, rotation) moves the offset without the user
    // scrolling, and at the page's end it would toggle the bars back and forth.
    guard !resized, let start = anchor else {
      anchor = metrics.y
      return false
    }
    if metrics.y <= 1 || metrics.contentHeight <= metrics.viewportHeight + 1 {
      anchor = metrics.y
      return set(collapsed: false)
    }
    let moved = metrics.y - start
    if isCollapsed {
      // Keep the furthest point down, so any scroll back up by the threshold expands.
      if moved > 0 { anchor = metrics.y }
      if moved <= -Self.threshold {
        anchor = metrics.y
        return set(collapsed: false)
      }
    } else {
      if moved < 0 { anchor = metrics.y }
      if moved >= Self.threshold, metrics.y >= Self.minimumOffset {
        anchor = metrics.y
        return set(collapsed: true)
      }
    }
    return false
  }

  /// Brings the bars back (a tap on the collapsed pill, a new page, editing the address).
  /// - Returns: Whether `isCollapsed` changed.
  @discardableResult
  public mutating func expand() -> Bool {
    anchor = nil
    return set(collapsed: false)
  }

  private mutating func set(collapsed: Bool) -> Bool {
    guard isCollapsed != collapsed else { return false }
    isCollapsed = collapsed
    return true
  }
}

/// Who drives the remote page, from this client's side: what the control button offers and the
/// line that says so.
nonisolated public struct RemoteControlStatus: Hashable, Sendable {
  /// The situation.
  public enum Kind: Hashable, Sendable {
    /// Not attached yet, reconnecting, or ended.
    case unavailable
    /// Attached to watch only.
    case viewing
    /// The agent drives; this client may take over.
    case agentBrowsing
    /// The agent asked for the user (a sign-in, a CAPTCHA), with its reason.
    case agentNeedsYou(String)
    /// This client holds control.
    case inControl
    /// The user holds control from another device.
    case otherDevice
  }

  /// The situation.
  public var kind: Kind
  /// Whether Take Over is offered.
  public var canTakeOver: Bool

  /// The status for a snapshot's connection and control.
  /// - Parameters:
  ///   - connection: The connection.
  ///   - control: The control state, once the host reported it.
  public init(connection: RemoteBrowserConnection, control: RemoteBrowserControl?) {
    guard case .attached(let mode) = connection else {
      kind = .unavailable
      canTakeOver = false
      return
    }
    let owner = control?.owner
    let holder = control?.holder
    let holdsControl = owner == .user && holder == .this
    canTakeOver = mode == .control && !holdsControl && holder != .other
    if let handoff = control?.handoff, owner == .agent {
      kind = .agentNeedsYou(handoff.reason)
    } else if mode != .control {
      kind = .viewing
    } else if holdsControl {
      kind = .inControl
    } else if owner == .user {
      kind = .otherDevice
    } else {
      kind = .agentBrowsing
    }
  }

  /// One line for the control strip and menus.
  public var message: String {
    switch kind {
    case .unavailable: "Not connected"
    case .viewing: "Viewing the agent's browser"
    case .agentBrowsing: "Agent is browsing"
    case .agentNeedsYou(let reason): "Agent needs you: \(reason)"
    case .inControl: "You're in control"
    case .otherDevice: "Another device is in control"
    }
  }

  /// Whether the agent is waiting for the user.
  public var needsYou: Bool {
    if case .agentNeedsYou = kind { return true }
    return false
  }
}

/// A remote viewport size in CSS pixels and its device pixel ratio.
nonisolated public struct RemoteViewportSize: Hashable, Sendable, Codable {
  /// Width, CSS px.
  public var width: Int
  /// Height, CSS px.
  public var height: Int
  /// Device pixel ratio (1 or 2; 2 is "sharp text" and costs four times the pixels).
  public var dpr: Double

  /// Creates a size.
  /// - Parameters:
  ///   - width: Width, CSS px.
  ///   - height: Height, CSS px.
  ///   - dpr: Device pixel ratio.
  public init(width: Int, height: Int, dpr: Double = 1) {
    self.width = width
    self.height = height
    self.dpr = dpr
  }

  /// The core's viewport, clamped to the protocol's 200–3840 px and DPR 1–3.
  public var viewport: RemoteViewport {
    func edge(_ value: Int) -> UInt32 { UInt32(min(max(value, 200), 3840)) }
    return RemoteViewport(width: edge(width), height: edge(height), dpr: min(max(dpr, 1), 3))
  }

  /// "1280 × 800", with "@2x" for DPR 2.
  public var label: String {
    let base = "\(width) \u{00D7} \(height)"
    return dpr > 1 ? "\(base) @\(Int(min(dpr, 3)))x" : base
  }
}

/// How the remote viewport relates to this view while this client holds control (design doc
/// section 16.1). A per-device preference; it changes nothing while the agent has the tab.
nonisolated public enum RemoteViewportMode: Hashable, Sendable, Codable {
  /// The remote keeps its size (the agent's), letterboxed to fit.
  case keep
  /// The remote takes this view's size at DPR 1 (desktop layout), following resizes.
  case fitWindow
  /// The remote takes a chosen size.
  case fixed(RemoteViewportSize)
  /// The remote becomes exactly this view: CSS px = points, DPR = screen scale, mobile layout;
  /// `site` also requests mobile websites (a mobile user agent).
  case mobile(site: Bool)

  /// Sizes offered under "Set Remote Size".
  public static let presets: [RemoteViewportSize] = [
    RemoteViewportSize(width: 1280, height: 800),
    RemoteViewportSize(width: 1440, height: 900),
    RemoteViewportSize(width: 1920, height: 1080),
    RemoteViewportSize(width: 1024, height: 768),
    RemoteViewportSize(width: 390, height: 844),
  ]

  /// The viewport to ask the host for, or `nil` for the agent's.
  /// - Parameters:
  ///   - viewSize: The remote view's size in points.
  ///   - screenScale: The screen's pixels per point.
  /// - Returns: The request, or `nil` to keep (or restore) the agent's viewport.
  public func request(viewSize: CGSize, screenScale: Double) -> RemoteViewportRequest? {
    switch self {
    case .keep:
      return nil
    case .fitWindow:
      return remoteViewportFit(
        viewWidth: viewSize.width, viewHeight: viewSize.height, sharpText: false
      ).map { RemoteViewportRequest(viewport: $0, mobile: .off) }
    case .fixed(let size):
      return RemoteViewportRequest(viewport: size.viewport, mobile: .off)
    case .mobile(let site):
      return remoteViewportMobile(
        viewWidth: viewSize.width, viewHeight: viewSize.height, screenScale: screenScale
      ).map { RemoteViewportRequest(viewport: $0, mobile: site ? .site : .layout) }
    }
  }

  /// Whether the requested viewport depends on the view's size.
  public var followsView: Bool {
    switch self {
    case .fitWindow, .mobile: true
    case .keep, .fixed: false
    }
  }

  /// Whether this is Mobile Size.
  public var isMobile: Bool {
    if case .mobile = self { return true }
    return false
  }

  /// Whether Mobile Size also asks for mobile websites (a mobile user agent).
  public var requestsMobileSite: Bool {
    if case .mobile(let site) = self { return site }
    return false
  }

  /// Double-tap zooms in the desktop modes; mobile pages fit the view, so taps there have no
  /// double-tap delay (as Safari does for `width=device-width` pages).
  public var allowsDoubleTapZoom: Bool { !isMobile }

  /// Desktop pages draw classic scroll bars whose thumb can be dragged; mobile pages use
  /// overlay scroll bars, so the client draws its own indicator instead.
  public var hasPageScrollBars: Bool { !isMobile }

  /// A short name for menus and accessibility.
  public var title: String {
    switch self {
    case .keep: "Keep Remote Size"
    case .fitWindow: "Fit to Window"
    case .fixed(let size): size.label
    case .mobile: "Mobile Size"
    }
  }
}

/// Reads and writes the per-device viewport mode.
nonisolated public enum RemoteViewportModeDefaults {
  /// The defaults key; UI tests set it with `-remoteBrowser.viewportMode '"<json>"'` (quoted
  /// as a plist string, since the argument domain drops an unquoted `{...}`).
  public static let key = "remoteBrowser.viewportMode"

  /// The saved mode, or `keep`.
  /// - Parameter defaults: The store.
  /// - Returns: The mode.
  public static func load(_ defaults: UserDefaults = .standard) -> RemoteViewportMode {
    guard let text = defaults.string(forKey: key), let data = text.data(using: .utf8) else {
      return .keep
    }
    do {
      return try JSONDecoder().decode(RemoteViewportMode.self, from: data)
    } catch {
      // A value from another build: start over with the default.
      log.error("Ignoring an unreadable remote viewport mode \(text): \(error)")
      return .keep
    }
  }

  /// Saves the mode.
  /// - Parameters:
  ///   - mode: The mode.
  ///   - defaults: The store.
  /// - Throws: An encoding error.
  public static func save(_ mode: RemoteViewportMode, _ defaults: UserDefaults = .standard)
    throws
  {
    defaults.set(try text(of: try JSONEncoder().encode(mode)), forKey: key)
  }

  /// Encoded JSON as text.
  static func text(of data: Data) throws -> String {
    guard let text = String(bytes: data, encoding: .utf8) else {
      throw CocoaError(.fileWriteInapplicableStringEncoding)
    }
    return text
  }

  private static let log = Logger(subsystem: "ai.omnigent.remote-browser", category: "viewport")
}

/// Native input (the shared `OmnigentInput` values) to the core's remote input records: view
/// points to CSS pixels, CEF modifier bits to the core's bits, wheel signs to the DOM's, and
/// macOS key codes to DOM `key` values. The core maps key codes to DOM `code`.
nonisolated public enum RemoteInputMapping {
  /// The core's modifier bits for CEF modifier bits.
  /// - Parameter modifiers: CEF bits.
  /// - Returns: Core bits.
  public static func modifiers(_ modifiers: InputModifiers) -> RemoteModifiers {
    var result: RemoteModifiers = []
    if modifiers.contains(.shift) { result.insert(.shift) }
    if modifiers.contains(.control) { result.insert(.control) }
    if modifiers.contains(.alt) { result.insert(.alt) }
    if modifiers.contains(.command) { result.insert(.meta) }
    if modifiers.contains(.capsLock) { result.insert(.capsLock) }
    if modifiers.contains(.leftMouse) { result.insert(.leftButton) }
    if modifiers.contains(.middleMouse) { result.insert(.middleButton) }
    if modifiers.contains(.rightMouse) { result.insert(.rightButton) }
    return result
  }

  /// A pointer event in viewport CSS pixels. Moves, presses and scrolls over the letterbox are
  /// dropped unless a button is held (a drag that left the page); releases are clamped. The
  /// held-button bits always include a pressed button and never a released one.
  /// - Parameters:
  ///   - input: The view-space event.
  ///   - geometry: The current fit.
  /// - Returns: The event, or `nil` when it is outside the page.
  public static func mouse(_ input: PointerInput, geometry: RemoteViewportGeometry)
    -> MouseInput?
  {
    let dragging = !input.modifiers.isDisjoint(with: [.leftMouse, .middleMouse, .rightMouse])
    let clamp: Bool
    switch input.kind {
    case .release, .leave: clamp = true
    case .move: clamp = dragging
    case .press, .wheel: clamp = false
    }
    guard let point = geometry.cssPoint(for: input.location, clamped: clamp) else { return nil }
    var held = modifiers(input.modifiers)
    switch input.kind {
    case .press: held.insert(buttonBit(input.button))
    case .release: held.remove(buttonBit(input.button))
    case .move, .wheel, .leave: break
    }
    var result = MouseInput(
      kind: kind(input.kind), x: point.x, y: point.y, button: nil, clicks: 0,
      modifiers: held.rawValue, dx: 0, dy: 0)
    switch input.kind {
    case .press, .release:
      result.button = button(input.button)
      result.clicks = UInt8(clamping: max(1, input.clickCount))
    case .wheel:
      // CEF deltas are positive toward the top; the DOM's deltaY is positive scrolling down.
      result.dx = -geometry.cssLength(input.deltaX)
      result.dy = -geometry.cssLength(input.deltaY)
    case .move, .leave:
      break
    }
    return result
  }

  /// The DOM `key` for a macOS virtual key code that names a key rather than typing text.
  /// - Parameter keyCode: `kVK_*`.
  /// - Returns: The key name, or `nil` for keys whose `key` is the text they type.
  public static func namedKey(macKeyCode keyCode: UInt16) -> String? {
    namedMacKeys[keyCode]
  }

  /// The DOM `key` for a USB HID keyboard usage that names a key (iOS hardware keyboards).
  /// - Parameter usage: The HID usage (page 7).
  /// - Returns: The key name, or `nil` for keys whose `key` is the text they type.
  public static func namedKey(hidUsage usage: UInt32) -> String? {
    if (0x3A...0x45).contains(usage) { return "F\(usage - 0x3A + 1)" }
    return namedHIDKeys[usage]
  }

  /// The DOM `key` for a key event: its name, else the characters it typed, else `Dead` (a dead
  /// key that started a composition) or `Unidentified`.
  /// - Parameters:
  ///   - keyCode: `kVK_*`.
  ///   - characters: The event's characters.
  /// - Returns: The DOM key.
  public static func key(macKeyCode keyCode: UInt16, characters: String) -> String {
    if let name = namedKey(macKeyCode: keyCode) { return name }
    if !characters.isEmpty, characters.unicodeScalars.allSatisfy({ $0.value >= 0x20 }) {
      return characters
    }
    return characters.isEmpty ? "Dead" : "Unidentified"
  }

  /// Key records for one key event's translated inputs. Text is sent as one `char` per typed
  /// character (not per UTF-16 unit), so surrogate pairs stay whole.
  /// - Parameters:
  ///   - inputs: The shared translator's output for the event.
  ///   - characters: The event's characters.
  /// - Returns: The records.
  public static func keys(_ inputs: [NativeKeyInput], characters: String) -> [KeyInput] {
    var result: [KeyInput] = []
    for input in inputs where input.kind != .char {
      let key = key(macKeyCode: input.nativeKeyCode, characters: characters)
      result.append(
        KeyInput(
          kind: input.kind == .keyUp ? .keyUp : .rawKeyDown, macKeyCode: input.nativeKeyCode,
          hidUsage: nil, code: nil, key: key, text: nil,
          modifiers: modifiers(input.modifiers).rawValue,
          repeat: input.modifiers.contains(.isRepeat)))
    }
    guard let down = inputs.first(where: { $0.kind == .rawKeyDown }),
      inputs.contains(where: { $0.kind == .char })
    else { return result }
    for character in characters
    where character.utf16.allSatisfy({ InputTranslator.insertsText($0) }) {
      let text = String(character)
      result.append(
        KeyInput(
          kind: .char, macKeyCode: down.nativeKeyCode, hidUsage: nil, code: nil,
          key: text == "\r" ? "Enter" : text, text: text,
          modifiers: modifiers(down.modifiers).rawValue,
          repeat: down.modifiers.contains(.isRepeat)))
    }
    return result
  }

  private static func kind(_ kind: PointerEventKind) -> MouseKind {
    switch kind {
    case .move: .move
    case .press: .down
    case .release: .up
    case .wheel: .wheel
    case .leave: .leave
    }
  }

  /// The held-button bit for a button.
  /// - Parameter button: The button.
  /// - Returns: Its bit.
  public static func buttonBit(_ button: MouseButton) -> RemoteModifiers {
    switch button {
    case .left: .leftButton
    case .middle: .middleButton
    case .right: .rightButton
    }
  }

  private static func buttonBit(_ button: PointerButton) -> RemoteModifiers {
    buttonBit(self.button(button))
  }

  private static func button(_ button: PointerButton) -> MouseButton {
    switch button {
    case .left: .left
    case .middle: .middle
    case .right: .right
    }
  }

  private static let namedHIDKeys: [UInt32: String] = [
    0x28: "Enter", 0x58: "Enter", 0x29: "Escape", 0x2A: "Backspace", 0x2B: "Tab",
    0x39: "CapsLock", 0x49: "Insert", 0x4A: "Home", 0x4B: "PageUp", 0x4C: "Delete", 0x4D: "End",
    0x4E: "PageDown", 0x4F: "ArrowRight", 0x50: "ArrowLeft", 0x51: "ArrowDown", 0x52: "ArrowUp",
    0x65: "ContextMenu", 0xE0: "Control", 0xE1: "Shift", 0xE2: "Alt", 0xE3: "Meta",
    0xE4: "Control", 0xE5: "Shift", 0xE6: "Alt", 0xE7: "Meta",
  ]

  private static let namedMacKeys: [UInt16: String] = [
    36: "Enter", 76: "Enter", 48: "Tab", 51: "Backspace", 117: "Delete", 53: "Escape",
    123: "ArrowLeft", 124: "ArrowRight", 125: "ArrowDown", 126: "ArrowUp", 115: "Home",
    119: "End", 116: "PageUp", 121: "PageDown", 114: "Insert", 71: "Clear",
    56: "Shift", 60: "Shift", 59: "Control", 62: "Control", 58: "Alt", 61: "Alt", 55: "Meta",
    54: "Meta", 57: "CapsLock", 63: "Fn", 110: "ContextMenu",
    122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8",
    101: "F9", 109: "F10", 103: "F11", 111: "F12", 105: "F13", 107: "F14", 113: "F15",
    106: "F16", 64: "F17", 79: "F18", 80: "F19", 90: "F20",
  ]
}

extension RemoteBrowserCursor {
  /// The native shape for the page's CSS cursor keyword; unknown keywords show an arrow.
  nonisolated public var pageCursor: PageCursor {
    switch keyword {
    case "pointer": return .hand
    case "text", "vertical-text": return .iBeam
    case "crosshair", "cell": return .crosshair
    case "wait", "progress": return .wait
    case "help": return .help
    case "ew-resize", "col-resize", "e-resize", "w-resize": return .resizeLeftRight
    case "ns-resize", "row-resize", "n-resize", "s-resize": return .resizeUpDown
    case "not-allowed", "no-drop": return .notAllowed
    case "grab": return .grab
    case "grabbing": return .grabbing
    case "none": return .none
    default: return .pointer
    }
  }
}
