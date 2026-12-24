public import AppKit
public import Foundation
internal import OWLProtocol
public import Observation
internal import os

/// One browsing context in the host: embed (through `LayerHost`), navigate, zoom, evaluate,
/// capture, and forward input (through `WebContentRenderer`).
@Observable
public final class WebView {
  /// Lifecycle of the view's browser in the host.
  public enum Status: Sendable, Hashable {
    /// Waiting for the host to be ready.
    case waitingForHost
    /// The host is creating the browser.
    case creating
    /// The browser exists and renders.
    case live
    /// The host is gone or could not create the browser. `reload()` recovers when possible.
    case unavailable(WebLayerError)
    /// Closed for good.
    case closed
  }

  /// Session-unique ID used on the wire.
  public let id: UInt64
  /// The profile whose storage the view uses.
  public let profile: Profile
  /// Lifecycle status.
  public internal(set) var status = Status.waitingForHost
  /// Current main-frame URL.
  public internal(set) var url: URL?
  /// Current document title.
  public internal(set) var title = ""
  /// Whether a main-frame load is in flight.
  public internal(set) var isLoading = false
  /// Load progress in `0...1`.
  public internal(set) var estimatedProgress: Double = 0
  /// Whether history has a previous entry.
  public internal(set) var canGoBack = false
  /// Whether history has a next entry.
  public internal(set) var canGoForward = false
  /// Most recent failure, cleared when a new navigation starts.
  public internal(set) var lastError: WebLayerError?
  /// Cursor the page wants.
  public internal(set) var cursor = WebCursor.pointer
  /// Zoom level; 0 is 100%, each step is 20%.
  public internal(set) var zoomLevel: Double = 0
  /// Prompts waiting for an answer, oldest first (protocol 1.1).
  public internal(set) var pendingPrompts: [WebPrompt] = []
  /// The page's icon URLs, best first (protocol 1.2).
  public internal(set) var faviconURLs: [URL] = []
  /// Whether a media element in the page is playing with sound (protocol 1.2).
  public internal(set) var isAudible = false
  /// Whether the view's audio is muted. Applied when the view is created (protocol 1.2).
  public internal(set) var isAudioMuted = false
  /// The back/forward list as the host last reported it (protocol 1.2); nil until then.
  public internal(set) var navigationHistory: WebNavigationHistory?
  /// Which page-opened windows are allowed. Applied in the host before the first navigation.
  public var popupPolicy = WebPopupPolicy.requireUserGesture {
    didSet { sendPolicies() }
  }
  /// Rules every navigation in this view must pass, enforced in the host (redirects and
  /// page-initiated navigations included). Popups inherit them. Nil allows everything.
  public var navigationRules: WebNavigationRules? {
    didSet { sendPolicies() }
  }
  /// The view that opened this one, for popups.
  public internal(set) weak var opener: WebView?
  /// Keeps the page rendering and taking input while no window shows it, for agent views that
  /// are never on screen. Hidden Chromium widgets drop input, so such views report themselves
  /// visible to the host regardless of where their hosting view is.
  /// Turning it off returns the view to what its hosting view last reported.
  public var rendersOffscreen = false {
    didSet { setVisible(reportedVisible) }
  }

  /// Input forwarding for the user and for agents.
  @ObservationIgnored public private(set) lazy var renderer = WebContentRenderer(webView: self)
  /// The layers to embed.
  @ObservationIgnored public let layerHost = LayerHost()
  /// Called for events that are not state, such as blocked features.
  @ObservationIgnored public var onEvent: ((WebViewEvent) -> Void)?
  /// Receives dialogs, permission prompts, file choosers, downloads, popups and the rest of the
  /// browser UI a page asks for. Without one, those requests are denied (protocol 1.0 behavior).
  @ObservationIgnored public weak var uiDelegate: (any WebViewUIDelegate)?
  /// IME: the composition's character rects in view points, as the host last reported them.
  @ObservationIgnored public internal(set) var compositionCharacterRects: [CGRect] = []
  /// The page's selected text, as the host last reported it.
  @ObservationIgnored public internal(set) var selectedText = ""
  /// The selection's range in the focused element, in UTF-16 units.
  @ObservationIgnored public internal(set) var selectedRange = NSRange(location: 0, length: 0)
  /// The operation the page accepts for the drag over it.
  @ObservationIgnored public internal(set) var dragOperation: WebDragOperations = []
  /// Called after any observable property changes. Lets adapters mirror state without
  /// observation tracking.
  @ObservationIgnored public var onStateChange: (() -> Void)?
  /// Frame counters.
  @ObservationIgnored public internal(set) var statistics = FrameStatistics()
  /// Each isolated world's execution context in the current document, by the world's name.
  @ObservationIgnored var isolatedContexts: [String: Int] = [:]

  @ObservationIgnored var requestedURL: URL?
  @ObservationIgnored var navigationPendingCreation = false
  @ObservationIgnored var size = CGSize(width: 800, height: 600)
  @ObservationIgnored var scale: Double = 2
  @ObservationIgnored var screenOrigin = CGPoint.zero
  /// What the host was told. A view is hidden until a hosting view reports it on screen, so one
  /// that never enters a window never renders.
  @ObservationIgnored var isVisible = false
  /// What the hosting view last reported, before `rendersOffscreen` overrides it.
  @ObservationIgnored var reportedVisible = false
  @ObservationIgnored var isFocused = false
  @ObservationIgnored var createdAt = ContinuousClock.now
  @ObservationIgnored var sawFirstFrame = false
  @ObservationIgnored var pendingFind: CheckedContinuation<FindResult, Never>?
  /// Set by `WebSurfaceView` to start a native drag the page began.
  @ObservationIgnored var agentDragCapture: AgentDragCapture?
  @ObservationIgnored var onStartDrag: ((WebDragStart) -> Void)?
  /// Freeze diagnostics: input sent against frames received (`WebView+Freeze.swift`).
  @ObservationIgnored var freeze = FreezeDetector()
  /// The host's last freeze report about this view.
  @ObservationIgnored var lastHostReport: HostHealthReport?
  /// Set by `WebSurfaceView`: whether clicks and typing can reach the page.
  @ObservationIgnored var surfaceState: (() -> WebSurfaceState)?

  /// net::ERR_ABORTED, reported when a navigation is stopped or superseded.
  static let netErrorAborted = -3

  var session: Session { profile.session }

  init(profile: Profile, id: UInt64, initialURL: URL?) {
    self.profile = profile
    self.id = id
    requestedURL = initialURL
    url = initialURL
  }

  // MARK: Navigation

  /// Starts a main-frame navigation, or remembers it until the view exists.
  public func load(_ url: URL) {
    guard status != .closed else { return }
    requestedURL = url
    lastError = nil
    if status == .live {
      send(.navigate, WireEncoder().string(.URL, url.absoluteString))
    } else {
      navigationPendingCreation = status == .creating
    }
    changed()
  }

  /// Navigates back.
  public func goBack() { sendIfLive(.goBack) }
  /// Navigates forward.
  public func goForward() { sendIfLive(.goForward) }
  /// Stops the current load.
  public func stopLoading() { sendIfLive(.stop) }

  /// Reloads the page. When the host has exited, restarts it and re-creates the view at its last
  /// URL.
  /// - Parameter ignoringCache: Revalidates every resource (hard reload). Hosts before 1.2 do a
  ///   normal reload.
  public func reload(ignoringCache: Bool = false) {
    switch status {
    case .live:
      send(.reload, WireEncoder().bool(.ignoreCache, ignoringCache))
    case .unavailable:
      status = .waitingForHost
      lastError = nil
      changed()
      session.recover()
    case .waitingForHost, .creating, .closed:
      break
    }
  }

  /// Sets the zoom level (0 is 100%).
  public func setZoomLevel(_ level: Double) {
    zoomLevel = level
    sendIfLive(.setZoom, WireEncoder().double(.zoomLevel, level))
    changed()
  }

  // MARK: Agent-facing calls

  /// Evaluates `script` in the main frame and returns its completion value. Promises are not
  /// awaited.
  public func evaluateJavaScript(_ script: String) async throws(WebLayerError) -> WebScriptValue {
    let reply = try await liveRequest(.evaluate, WireEncoder().string(.script, script))
    let json = reply.string(.JSON) ?? ""
    guard reply.bool(.success) else {
      throw .devToolsFailed(
        method: "Runtime.evaluate", message: DevToolsJSON.failureMessage(json))
    }
    return try WebScriptValue.fromEvaluateResult(json: json)
  }

  /// Captures what the user sees, including an open popup such as a `<select>` menu, as PNG.
  public func snapshotPNG() async throws(WebLayerError) -> Data {
    let reply = try await liveRequest(.snapshot)
    guard reply.bool(.success), let png = reply.data(.PNG) else {
      throw .snapshotFailed(reply.string(.message) ?? "The host returned no image.")
    }
    return png
  }

  /// Runs a Chrome DevTools Protocol method and returns its JSON result.
  public func callDevToolsMethod(_ method: String, paramsJSON: String? = nil)
    async throws(WebLayerError) -> String
  {
    var fields = WireEncoder().string(.method, method)
    if let paramsJSON { fields = fields.string(.JSON, paramsJSON) }
    let reply = try await liveRequest(.devToolsMethod, fields)
    let json = reply.string(.JSON) ?? ""
    guard reply.bool(.success) else {
      throw .devToolsFailed(method: method, message: DevToolsJSON.failureMessage(json))
    }
    return json
  }

  /// Highlights the next match for `text`.
  public func find(_ text: String, forward: Bool = true, caseSensitive: Bool = false)
    async throws(WebLayerError) -> FindResult
  {
    guard status == .live else { throw status == .closed ? .viewClosed : .notReady }
    finishFind(FindResult(matchCount: 0, activeMatch: nil))
    try session.post(
      .find, target: id,
      WireEncoder().string(.text, text).bool(.forward, forward).bool(.matchCase, caseSensitive)
        .bool(.findNext, true))
    return await withCheckedContinuation { pendingFind = $0 }
  }

  /// Clears find highlights.
  public func stopFinding() {
    finishFind(FindResult(matchCount: 0, activeMatch: nil))
    sendIfLive(.stopFind)
  }

  /// Opens Chromium DevTools for this view in a host window.
  public func showDevTools() throws(WebLayerError) {
    guard status == .live else { throw .notReady }
    try session.post(.showDevTools, target: id)
  }

  /// Closes the view and its browser. Idempotent.
  public func close() {
    guard status != .closed else { return }
    let wasLive = status == .live || status == .creating
    status = .closed
    isLoading = false
    finishFind(FindResult(matchCount: 0, activeMatch: nil))
    withdrawPrompts(reason: "The view was closed.")
    layerHost.reset()
    if wasLive {
      do {
        try session.post(.viewClose, target: id)
      } catch {
        Logger.view.error(
          "ViewClose for \(self.id) failed: \(error.localizedDescription, privacy: .public)")
      }
    }
    session.unregister(self)
    changed()
  }

  // MARK: Geometry and focus, from the hosting view

  /// Reports the view's size in points, backing scale and screen origin (top-left).
  public func updateGeometry(size: CGSize, scale: Double, screenOrigin: CGPoint) {
    guard size != self.size || scale != self.scale || screenOrigin != self.screenOrigin else {
      return
    }
    self.size = size
    self.scale = scale
    self.screenOrigin = screenOrigin
    sendIfLive(.viewResize, geometryFields())
  }

  /// Reports whether the view is on screen; hidden views stop rendering.
  public func setVisible(_ visible: Bool) {
    reportedVisible = visible
    let visible = visible || rendersOffscreen
    guard visible != isVisible else { return }
    isVisible = visible
    sendIfLive(.viewVisibility, WireEncoder().bool(.visible, visible))
    logFreezeTransition(visible ? "shown" : "hidden")
  }

  /// Reports keyboard focus.
  public func setFocused(_ focused: Bool) {
    guard focused != isFocused else { return }
    isFocused = focused
    sendIfLive(.viewFocus, WireEncoder().bool(.focused, focused))
    logFreezeTransition(focused ? "focused" : "blurred")
  }

  // MARK: Helpers

  func geometryFields() -> WireEncoder {
    WireEncoder()
      .double(.width, max(1, size.width))
      .double(.height, max(1, size.height))
      .double(.scale, scale)
      .double(.screenX, screenOrigin.x)
      .double(.screenY, screenOrigin.y)
  }

  private func liveRequest(_ kind: OWLMessageKind, _ fields: WireEncoder = WireEncoder())
    async throws(WebLayerError) -> WireDecoder
  {
    switch status {
    case .live:
      return try await session.request(kind, target: id, fields)
    case .closed:
      throw .viewClosed
    case .unavailable(let error):
      throw error
    case .waitingForHost, .creating:
      throw .notReady
    }
  }

  func sendIfLive(_ kind: OWLMessageKind, _ fields: WireEncoder = WireEncoder()) {
    guard status == .live else { return }
    send(kind, fields)
  }

  func send(_ kind: OWLMessageKind, _ fields: WireEncoder = WireEncoder()) {
    do {
      try session.post(kind, target: id, fields)
    } catch {
      Logger.view.error(
        "Message \(kind.rawValue) for view \(self.id) failed: \(error.localizedDescription, privacy: .public)"
      )
      lastError = error
      changed()
    }
  }

  func finishFind(_ result: FindResult) {
    pendingFind?.resume(returning: result)
    pendingFind = nil
  }

  func changed() {
    onStateChange?()
  }
}

/// Result of a find-in-page request.
nonisolated public struct FindResult: Hashable, Sendable {
  /// Total matches.
  public let matchCount: Int
  /// One-based index of the highlighted match, or nil when there is none.
  public let activeMatch: Int?

  /// Whether at least one match exists.
  public var matchFound: Bool { matchCount > 0 }
}

/// Things a view reports besides state changes.
nonisolated public enum WebViewEvent: Sendable, Hashable {
  /// The page asked for UI the web layer does not project yet; it was denied.
  case featureBlocked(feature: String, detail: String)
  /// The page tried to download a file.
  case downloadBlocked(URL?)
  /// The renderer process exited.
  case rendererTerminated(String)
  /// The first frame after creation was presented, this long after the view was created.
  case firstFramePresented(Duration)
  /// The navigation rules stopped a navigation (protocol 1.1).
  case navigationBlocked(url: URL?, reason: String)
  /// The popup policy stopped a new window (protocol 1.1).
  case popupBlocked(WebBlockedPopup)
  /// The page started dragging content out (protocol 1.1).
  case dragStarted(WebDragData)
}

/// Mouse cursor the page asks for.
nonisolated public enum WebCursor: Sendable, Hashable {
  /// Arrow.
  case pointer
  /// Pointing hand.
  case hand
  /// Text I-beam.
  case iBeam
  /// Crosshair.
  case crosshair
  /// Busy; shown as an arrow.
  case wait
  /// Help.
  case help
  /// Horizontal resize.
  case resizeLeftRight
  /// Vertical resize.
  case resizeUpDown
  /// Not allowed.
  case notAllowed
  /// Open hand.
  case grab
  /// Closed hand.
  case grabbing
  /// Hidden.
  case none

  private static let wireValues: [OWLCursor: Self] = [
    .hand: .hand, .iBeam: .iBeam, .cross: .crosshair, .wait: .wait, .help: .help,
    .resizeEastWest: .resizeLeftRight, .resizeNorthSouth: .resizeUpDown,
    .notAllowed: .notAllowed, .grab: .grab, .grabbing: .grabbing, .none: .none,
  ]

  init(wire value: UInt64) {
    self = OWLCursor(rawValue: value).flatMap { Self.wireValues[$0] } ?? .pointer
  }
}

/// Frame delivery counters for one view, for diagnostics and the rendering spike.
nonisolated public struct FrameStatistics: Sendable, Hashable {
  /// Frames shown.
  public var framesPresented = 0
  /// Frames the host dropped because every buffer was busy.
  public var framesDropped: UInt64 = 0
  /// When dropped frames were last logged, in uptime nanoseconds: at most one line a second.
  var droppedFramesLoggedAt: UInt64 = 0
  /// Host paint callback to presentation, per frame, in microseconds. In IOSurface mode this
  /// ends when the client sets the layer contents; in remote-layer mode when the host commits.
  public var latencyMicroseconds: [Double] = []
  /// Host GPU copy time per frame, in microseconds.
  public var copyMicroseconds: [Double] = []

  mutating func record(latency: Double, copy: Double) {
    framesPresented += 1
    latencyMicroseconds.append(latency)
    copyMicroseconds.append(copy)
    if latencyMicroseconds.count > 600 {
      latencyMicroseconds.removeFirst(latencyMicroseconds.count - 600)
      copyMicroseconds.removeFirst(copyMicroseconds.count - 600)
    }
  }
}

/// One entry of a view's back/forward list.
nonisolated public struct WebNavigationEntry: Sendable, Hashable, Codable {
  /// The entry's URL.
  public let url: URL
  /// The entry's title, empty when unknown.
  public let title: String

  /// Creates an entry.
  public init(url: URL, title: String) {
    self.url = url
    self.title = title
  }
}

/// A view's back/forward list (protocol 1.2).
nonisolated public struct WebNavigationHistory: Sendable, Hashable, Codable {
  /// Every entry, oldest first.
  public let entries: [WebNavigationEntry]
  /// The current entry's index in `entries`.
  public let currentIndex: Int

  /// Creates a list; `currentIndex` is clamped to the entries.
  public init(entries: [WebNavigationEntry], currentIndex: Int) {
    self.entries = entries
    self.currentIndex = entries.isEmpty ? 0 : min(max(0, currentIndex), entries.count - 1)
  }

  /// Parses the NavigationHistory JSON (owl_protocol.h). Entries whose URL does not parse are
  /// dropped and the index adjusted.
  static func parse(json: String) throws(WebLayerError) -> Self {
    let wire: WireNavigationHistory
    do {
      wire = try JSONDecoder().decode(WireNavigationHistory.self, from: Data(json.utf8))
    } catch {
      throw .invalidArgument("NavigationHistory JSON is malformed: \(error.localizedDescription)")
    }
    var entries: [WebNavigationEntry] = []
    var current = 0
    for (index, entry) in wire.entries.enumerated() {
      guard let url = URL(string: entry.url) else { continue }
      if index <= wire.index { current = entries.count }
      entries.append(WebNavigationEntry(url: url, title: entry.title ?? ""))
    }
    return Self(entries: entries, currentIndex: current)
  }
}

/// The NavigationHistory JSON (owl_protocol.h).
nonisolated private struct WireNavigationHistory: Decodable {
  let index: Int
  let entries: [WireNavigationEntry]
}

nonisolated private struct WireNavigationEntry: Decodable {
  let url: String
  let title: String?
}

/// Browsing state from 1.2 hosts: favicons, history, audio.
extension WebView {
  /// Mutes or unmutes the view's audio. Remembered and applied once the view exists; ignored by
  /// hosts before 1.2, which `featureBlocked` reports.
  public func setAudioMuted(_ muted: Bool) {
    guard muted != isAudioMuted else { return }
    isAudioMuted = muted
    if status == .live { sendMuted() }
    changed()
  }

  func sendMuted() {
    guard session.supportsBrowsing else {
      lastError = .featureBlocked(
        feature: "Muting a tab", detail: "The Chromium web host is older than protocol 1.2.")
      onEvent?(.featureBlocked(feature: "Muting a tab", detail: "Host protocol before 1.2."))
      return
    }
    send(.setAudioMuted, WireEncoder().bool(.muted, isAudioMuted))
  }

  /// Handles 1.2 view events; false for anything else.
  func handleBrowsing(_ kind: OWLMessageKind, _ fields: WireDecoder) -> Bool {
    switch kind {
    case .faviconURLChanged:
      do {
        let strings = try JSONDecoder().decode(
          [String].self, from: Data((fields.string(.JSON) ?? "[]").utf8))
        faviconURLs = strings.compactMap(URL.init(string:))
      } catch {
        Logger.view.error("View \(self.id) got malformed favicon URLs.")
        lastError = .invalidArgument(
          "FaviconURLChanged JSON is malformed: \(error.localizedDescription)")
      }
    case .navigationHistory:
      do throws(WebLayerError) {
        navigationHistory = try WebNavigationHistory.parse(json: fields.string(.JSON) ?? "")
      } catch {
        Logger.view.error(
          "View \(self.id) got bad history: \(error.localizedDescription, privacy: .public)")
        lastError = error
      }
    case .audioStateChanged:
      isAudible = fields.bool(.audible)
      isAudioMuted = fields.bool(.muted)
    default:
      return false
    }
    return true
  }
}

/// An Edit menu action the page runs in its focused frame (protocol 1.6). See DESIGN.md,
/// "Editing commands".
nonisolated enum WebEditingCommand: Sendable, Hashable, CaseIterable {
  case undo
  case redo
  case cut
  case copy
  case paste
  /// Pastes the pasteboard's text without its formatting.
  case pasteAndMatchStyle
  /// Deletes the selection and leaves the pasteboard alone.
  case delete
  case selectAll

  var wire: OWLEditCommand {
    switch self {
    case .undo: .undo
    case .redo: .redo
    case .cut: .cut
    case .copy: .copy
    case .paste: .paste
    case .pasteAndMatchStyle: .pasteAndMatchStyle
    case .delete: .delete
    case .selectAll: .selectAll
    }
  }
}

extension Session {
  /// Whether the running host runs editing commands (Undo, Redo, Cut, Copy, Paste, Paste and
  /// Match Style, Delete, Select All): protocol 1.6 or later. Older hosts are never sent one.
  public var supportsEditingCommands: Bool {
    isReady && hostMinor >= UInt64(OWL_PROTOCOL_MINOR_EDITING)
  }
}

/// Editing commands for 1.6 hosts. This is the user's path only: Cut, Copy and Paste use the
/// user's pasteboard, so agent input has no way to reach it. See DESIGN.md, "Agent input".
extension WebView {
  /// Whether the page can run an editing command now: it is live and its host is 1.6 or later.
  var canPerformEditingCommands: Bool {
    status == .live && session.supportsEditingCommands
  }

  /// Runs `command` in the page's focused frame. Dropped while the view is not live; an older
  /// host is not sent it, which `featureBlocked` reports.
  func performEditingCommand(_ command: WebEditingCommand) {
    guard status == .live else { return }
    guard session.supportsEditingCommands else {
      let feature = "Editing commands"
      lastError = .featureBlocked(
        feature: feature, detail: "The Chromium web host is older than protocol 1.6.")
      onEvent?(.featureBlocked(feature: feature, detail: "Host protocol before 1.6."))
      return
    }
    send(.editCommand, WireEncoder().u64(.editCommand, command.wire.rawValue))
  }
  // MARK: Isolated worlds
  // Scripts in a world of their own: an isolated world DevTools makes for the main frame's
  // document, where the page's scripts can neither see their globals nor change the built-ins
  // they call, as WebKit's content worlds.

  /// Evaluates `script` in the main frame in the isolated world `worldName` and returns its
  /// completion value. Promises are not awaited. The world is made for a document on first use;
  /// a navigation retires it with its document, and the next call makes the new document's.
  public func evaluateIsolatedJavaScript(_ script: String, worldName: String)
    async throws(WebLayerError) -> WebScriptValue
  {
    if let context = isolatedContexts[worldName] {
      do {
        return try await evaluate(script, inContext: context)
      } catch WebLayerError.devToolsFailed {
        // DevTools no longer finds the context: its document went, so make the new one's.
        if isolatedContexts[worldName] == context { isolatedContexts[worldName] = nil }
      }
    }
    let context = try await makeIsolatedWorld(worldName)
    isolatedContexts[worldName] = context
    return try await evaluate(script, inContext: context)
  }

  private struct IsolatedWorldParams: Encodable {
    let frameId: String
    let worldName: String
    // DevTools' own spelling.
    let grantUniveralAccess = false
  }

  private struct EvaluateParams: Encodable {
    let expression: String
    let contextId: Int
    let returnByValue = true
  }

  /// A new isolated world in the main frame's current document; its execution context id.
  private func makeIsolatedWorld(_ worldName: String) async throws(WebLayerError) -> Int {
    let treeMethod = "Page.getFrameTree"
    let tree = try DevToolsJSON.object(try await callDevToolsMethod(treeMethod), method: treeMethod)
    guard let frameTree = tree["frameTree"] as? [String: Any],
      let frame = frameTree["frame"] as? [String: Any], let frameID = frame["id"] as? String
    else { throw .devToolsFailed(method: treeMethod, message: "The page has no main frame.") }
    let worldMethod = "Page.createIsolatedWorld"
    let params = try Self.json(IsolatedWorldParams(frameId: frameID, worldName: worldName))
    let reply = try DevToolsJSON.object(
      try await callDevToolsMethod(worldMethod, paramsJSON: params), method: worldMethod)
    guard let context = reply["executionContextId"] as? Int else {
      throw .devToolsFailed(method: worldMethod, message: "No execution context was made.")
    }
    return context
  }

  private func evaluate(_ script: String, inContext context: Int)
    async throws(WebLayerError) -> WebScriptValue
  {
    let params = try Self.json(EvaluateParams(expression: script, contextId: context))
    let json = try await callDevToolsMethod("Runtime.evaluate", paramsJSON: params)
    return try WebScriptValue.fromEvaluateResult(json: json)
  }

  private static func json(_ value: some Encodable) throws(WebLayerError) -> String {
    let data: Data
    do {
      data = try JSONEncoder().encode(value)
    } catch {
      throw .invalidArgument(
        "DevTools parameters couldn't be encoded: \(error.localizedDescription)")
    }
    guard let text = String(bytes: data, encoding: .utf8) else {
      throw .invalidArgument("DevTools parameters weren't UTF-8.")
    }
    return text
  }
}

/// A navigation to a scheme the engine does not handle, such as Okta Verify's
/// `com-okta-authenticator:` (protocol 1.3). The host never opens it; the app decides.
nonisolated public struct WebExternalURLRequest: Sendable, Hashable {
  /// The URL to hand to the OS.
  public let url: URL
  /// The frame that navigated, when known.
  public let origin: URL?

  /// Creates a request.
  public init(url: URL, origin: URL?) {
    self.url = url
    self.origin = origin
  }
}

/// Protocol 1.3 sign-in plumbing. See DESIGN.md, "Sign-in (protocol 1.3)".
extension WebView {
  func handleSignIn(_ kind: OWLMessageKind, _ fields: WireDecoder) -> Bool {
    guard kind == .externalProtocol else { return false }
    guard let url = fields.string(.URL).flatMap(URL.init(string:)) else {
      let detail = "The host sent an external URL that does not parse."
      lastError = .featureBlocked(feature: "Opening an external application", detail: detail)
      onEvent?(.featureBlocked(feature: "Opening an external application", detail: detail))
      return true
    }
    let request = WebExternalURLRequest(
      url: url, origin: fields.string(.origin).flatMap(URL.init(string:)))
    if let uiDelegate {
      uiDelegate.webView(self, wantsToOpenExternally: request)
    } else {
      reportUnhandledExternalURL(request)
    }
    return true
  }

  /// Records that nothing opened `request`.
  func reportUnhandledExternalURL(_ request: WebExternalURLRequest) {
    let feature = "Opening an external application"
    let detail = "Nothing handled \(request.url.scheme ?? "the"): link in view \(id)."
    lastError = .featureBlocked(feature: feature, detail: detail)
    onEvent?(.featureBlocked(feature: feature, detail: detail))
  }
}

struct AgentDragData {
  let fields: [String: Any]
}

/// Captures only the active gesture's event on its own view.
final class AgentDragCapture {
  var event: String?

  func data() throws(WebLayerError) -> AgentDragData? {
    guard let event else { return nil }
    guard let object = try? JSONSerialization.jsonObject(with: Data(event.utf8)) as? [String: Any],
      let data = object["data"] as? [String: Any], data["items"] is [[String: Any]],
      data["dragOperationsMask"] is Int, (data["files"] as? [Any] ?? []).isEmpty
    else { throw .invalidArgument("This drag contains files or unreadable transfer data.") }
    return AgentDragData(fields: data)
  }
}

extension WebView {
  /// Drags inside this page and reports whether Chromium recognized an HTML drag.
  public func agentDrag(
    from start: CGPoint, to end: CGPoint, remeasure: () async throws -> CGPoint
  ) async throws(WebLayerError) -> Bool {
    guard session.hostMinor >= UInt64(OWL_PROTOCOL_MINOR_AGENT_DRAG) else {
      throw .featureBlocked(
        feature: "Drag", detail: "Update the bundled Chromium host to use drag.")
    }
    guard agentDragCapture == nil else { throw .invalidArgument("A drag is already in progress.") }
    let capture = AgentDragCapture()
    agentDragCapture = capture
    defer { agentDragCapture = nil }
    try await dragCommand("Input.setInterceptDrags", ["enabled": true])
    var point = start
    var pressed = false
    var dropped = false
    do {
      try await mouse("mouseMoved", start, held: false)
      try await mouse("mousePressed", start, held: true)
      pressed = true
      point = try await moveToDrop(from: start, to: end, remeasure: remeasure)
      let data = try capture.data()
      if let data {
        try await dragEvent("dragEnter", point, data)
        try await dragEvent("dragOver", point, data)
      }
      point = try await settleDrop(at: point, data: data, remeasure: remeasure)
      if let data {
        try await dragEvent("drop", point, data)
        dropped = true
      }
      try await mouse("mouseReleased", point, held: false)
      pressed = false
      try await dragCommand("Input.setInterceptDrags", ["enabled": false])
      return data != nil
    } catch {
      await cancelAgentDrag(capture, at: point, pressed: pressed, dropped: dropped)
      throw (error as? WebLayerError) ?? .invalidArgument(error.localizedDescription)
    }
  }

  private func cancelAgentDrag(
    _ capture: AgentDragCapture, at point: CGPoint, pressed: Bool, dropped: Bool
  ) async {
    if capture.event != nil && !dropped {
      let empty = AgentDragData(fields: ["items": [], "dragOperationsMask": 0])
      try? await dragEvent("dragCancel", point, (try? capture.data()) ?? empty)
    }
    if pressed { try? await mouse("mouseReleased", point, held: false) }
    try? await dragCommand("Input.setInterceptDrags", ["enabled": false])
  }

  private func moveToDrop(
    from start: CGPoint, to end: CGPoint, remeasure: () async throws -> CGPoint
  ) async throws -> CGPoint {
    var point = start
    var destination = end
    for step in 1...8 {
      let progress = CGFloat(step) / 8
      point = CGPoint(
        x: start.x + (destination.x - start.x) * progress,
        y: start.y + (destination.y - start.y) * progress)
      try await mouse("mouseMoved", point, held: true)
      if step == 1 { destination = try await remeasure() }
    }
    return point
  }

  private func settleDrop(
    at initial: CGPoint, data: AgentDragData?, remeasure: () async throws -> CGPoint
  ) async throws -> CGPoint {
    var point = initial
    for _ in 0..<3 {
      let destination = try await remeasure()
      if point.distance(to: destination) <= 1 { break }
      point = destination
      try await mouse("mouseMoved", point, held: true)
      if let data { try await dragEvent("dragOver", point, data) }
    }
    guard point.distance(to: try await remeasure()) <= 1 else {
      throw WebLayerError.invalidArgument("The drop target is still moving.")
    }
    return point
  }

  private func mouse(_ type: String, _ point: CGPoint, held: Bool) async throws(WebLayerError) {
    var params: [String: Any] = [
      "type": type, "x": point.x, "y": point.y,
      "button": type == "mouseMoved" && !held ? "none" : "left",
      "buttons": held ? 1 : 0,
    ]
    if type != "mouseMoved" { params["clickCount"] = 1 }
    try await dragCommand("Input.dispatchMouseEvent", params)
  }

  private func dragEvent(_ type: String, _ point: CGPoint, _ data: AgentDragData)
    async throws(WebLayerError)
  {
    try await dragCommand(
      "Input.dispatchDragEvent", ["type": type, "x": point.x, "y": point.y, "data": data.fields])
  }

  private func dragCommand(_ method: String, _ params: [String: Any]) async throws(WebLayerError) {
    guard let bytes = try? JSONSerialization.data(withJSONObject: params),
      let json = String(data: bytes, encoding: .utf8)
    else {
      throw .invalidArgument("The page returned invalid drag data.")
    }
    _ = try await callDevToolsMethod(method, paramsJSON: json)
  }
}

extension CGPoint {
  fileprivate func distance(to point: Self) -> CGFloat { hypot(x - point.x, y - point.y) }
}

/// A JavaScript value returned from evaluation.
nonisolated public enum WebScriptValue: Hashable, Sendable {
  /// `undefined`.
  case undefined
  /// `null`.
  case null
  /// A boolean.
  case bool(Bool)
  /// A number. `NaN` and infinities are preserved.
  case number(Double)
  /// A string.
  case string(String)
  /// An array.
  case array([Self])
  /// A plain object.
  case object([String: Self])

  /// The string payload, if this is a string.
  public var stringValue: String? {
    if case .string(let value) = self { return value }
    return nil
  }

  /// Converts a `JSONSerialization` object graph.
  init(json object: Any) throws(WebLayerError) {
    if CFGetTypeID(object as CFTypeRef) == CFBooleanGetTypeID(), let bool = object as? Bool {
      self = .bool(bool)
      return
    }
    switch object {
    case is NSNull:
      self = .null
    case let string as String:
      self = .string(string)
    case let number as Double:
      self = .number(number)
    case let integer as Int:
      self = .number(Double(integer))
    case let array as [Any]:
      self = .array(try array.map { element throws(WebLayerError) in try Self(json: element) })
    case let dictionary as [String: Any]:
      var values: [String: Self] = [:]
      for (key, element) in dictionary {
        values[key] = try Self(json: element)
      }
      self = .object(values)
    default:
      throw .unsupportedScriptResult(String(describing: type(of: object)))
    }
  }

  /// Parses a Chrome DevTools Protocol `Runtime.evaluate` result.
  /// - Throws: `.scriptFailed` for exceptions, `.devToolsFailed` for malformed results, and
  ///   `.unsupportedScriptResult` for values that cannot be returned by value.
  static func fromEvaluateResult(json: String) throws(WebLayerError) -> Self {
    let root = try DevToolsJSON.object(json, method: "Runtime.evaluate")
    if let details = root["exceptionDetails"] as? [String: Any] {
      let exception = details["exception"] as? [String: Any]
      throw .scriptFailed(
        exception?["description"] as? String ?? details["text"] as? String
          ?? "Uncaught exception")
    }
    guard let result = root["result"] as? [String: Any] else {
      throw .devToolsFailed(method: "Runtime.evaluate", message: "Missing result: \(json)")
    }
    if let unserializable = result["unserializableValue"] as? String {
      switch unserializable {
      case "NaN": return .number(.nan)
      case "Infinity": return .number(.infinity)
      case "-Infinity": return .number(-.infinity)
      case "-0": return .number(-0.0)
      default: return .string(unserializable)
      }
    }
    if result["type"] as? String == "undefined" {
      return .undefined
    }
    guard let value = result["value"] else {
      throw .unsupportedScriptResult(
        result["className"] as? String ?? result["type"] as? String ?? "unknown")
    }
    return try Self(json: value)
  }
}

/// JSON helpers for DevTools Protocol replies.
nonisolated enum DevToolsJSON {
  static func object(_ json: String, method: String) throws(WebLayerError) -> [String: Any] {
    let parsed: Any
    do {
      parsed = try JSONSerialization.jsonObject(with: Data(json.utf8), options: [.fragmentsAllowed])
    } catch {
      throw .devToolsFailed(method: method, message: "Invalid JSON: \(error.localizedDescription)")
    }
    guard let object = parsed as? [String: Any] else {
      throw .devToolsFailed(method: method, message: "Expected a JSON object: \(json)")
    }
    return object
  }

  /// The error message of a failed call, as CEF reports it. Text that is not a JSON object with
  /// a `message` is returned whole, so nothing is lost.
  static func failureMessage(_ json: String) -> String {
    guard let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)),
      let message = (object as? [String: Any])?["message"] as? String
    else {
      return json
    }
    return message
  }
}
