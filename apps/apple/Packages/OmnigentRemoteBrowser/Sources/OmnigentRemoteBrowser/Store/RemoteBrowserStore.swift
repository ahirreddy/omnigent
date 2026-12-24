public import CoreGraphics
public import Foundation
public import Observation
public import OmnigentBrowser
public import OmnigentCoreFFI
import os

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

typealias PendingChromeFrame = (received: ContinuousClock.Instant, frame: ChromeBrowserFrame)

/// One remote tab's live state over the core's driver: snapshots for the chrome, video straight
/// to the attached renderer (never through observation), and input and navigation back to the
/// driver. Listener callbacks arrive on background threads and are applied here in order.
@Observable
public final class RemoteBrowserStore {
  /// The session the tab belongs to.
  public let sessionID: String
  /// The host's tab id.
  public let tabID: String
  /// Whether this tab streams the session's headless Chrome.
  public var isChrome: Bool { RemoteBrowserTabs.isChromeTab(tabID) }
  /// The latest snapshot.
  public private(set) var snapshot: RemoteBrowserSnapshot
  /// The current driver has streamed successfully.
  @ObservationIgnored private(set) var wasAttached = false
  /// The latest JPEG still or thumbnail.
  public private(set) var still: StillImage?
  /// The latest notice the user can act on, shown for a few seconds. Diagnostics go to the
  /// log only.
  public private(set) var notice: String?
  /// How the remote viewport follows this view while this client holds control; saved per
  /// device.
  public var viewportMode: RemoteViewportMode {
    didSet {
      guard viewportMode != oldValue else { return }
      do {
        try RemoteViewportModeDefaults.save(viewportMode)
      } catch {
        Self.log.error("Could not save the viewport mode: \(error)")
      }
      applyViewport()
    }
  }
  /// The local pasteboard for copy and paste.
  @ObservationIgnored public var pasteboard: any RemotePasteboard = SystemPasteboard()
  /// Why the tab closed, once it did.
  public private(set) var closedReason: RemoteTabClosedReason?
  /// The URL the tab last showed, kept when it ends so it can be reopened.
  public private(set) var lastURL: String
  /// Search engine for address-field text that is not a URL.
  public var searchEngine = BrowserSearchEngine.google
  /// The local zoom in percent while the page is magnified (iOS), as the view reports it.
  public internal(set) var zoomPercent: Int?
  /// Counts ``resetZoom()`` requests; the view zooms back out when it changes.
  var zoomResets = 0
  /// The colour along the page's top edge when it is uniform, sampled from the video (iOS), for
  /// tinting the bars as Safari does with a page's theme colour.
  public internal(set) var edgeColor: RemoteEdgeColor?

  /// Receives video; the view's renderer while it is on screen.
  @ObservationIgnored public weak var renderer: RemoteVideoRenderer? {
    didSet { rendererChanged(from: oldValue) }
  }

  var pendingStreamChange: RemoteStreamChange?
  @ObservationIgnored var streamChangeExpiry: Task<Void, Never>?
  @ObservationIgnored var streamInspectors = 0
  @ObservationIgnored private(set) var driver: (any RemoteBrowserDriverProtocol)?
  @ObservationIgnored private var events: Task<Void, Never>?
  @ObservationIgnored private var decoding: Task<Void, Never>?
  @ObservationIgnored private var visibleSince: ContinuousClock.Instant? = .now
  @ObservationIgnored var composition: String?
  @ObservationIgnored private(set) var picture: ChromePicture?
  @ObservationIgnored private var viewSize = CGSize.zero
  @ObservationIgnored private var screenScale = 1.0
  @ObservationIgnored private var pendingViewport: Task<Void, Never>?
  @ObservationIgnored private var noticeExpiry: Task<Void, Never>?
  @ObservationIgnored var edgeSample: Task<Void, Never>?

  /// Creates a store, not yet attached.
  /// - Parameters:
  ///   - sessionID: The session.
  ///   - tabID: The tab.
  ///   - lastURL: The URL saved with the tab, shown until the host reports one.
  ///   - profile: The profile saved with the tab.
  public init(sessionID: String, tabID: String, lastURL: String = "", profile: String = "default") {
    self.sessionID = sessionID
    self.tabID = tabID
    self.lastURL = lastURL
    snapshot = .initial(url: lastURL, profile: profile)
    viewportMode =
      RemoteBrowserTabs.isChromeTab(tabID) ? .fitWindow : RemoteViewportModeDefaults.load()
  }

  /// The navigation state; until the host reports a URL (or after the tab ended), the last
  /// known one.
  public var navigation: RemoteBrowserNav {
    var nav =
      snapshot.nav
      ?? RemoteBrowserNav(
        url: "", title: "", loading: false, progress: 1, canGoBack: false, canGoForward: false,
        faviconUrl: nil)
    if nav.url.isEmpty { nav.url = lastURL }
    return nav
  }

  /// The profile.
  public var profile: String { snapshot.profile ?? "default" }

  /// Whether the remote tab is gone.
  public var isEnded: Bool { snapshot.isEnded }

  /// Whether this client may send input: attached for control and holding it.
  public var canSendInput: Bool {
    guard case .attached(.control) = snapshot.connection else { return false }
    return snapshot.control?.holder == .this
  }

  /// Chrome grants navigation along with input and doesn't implement Stop.
  var navigationDisabled: Bool { isEnded || (isChrome && !canSendInput) }
  var loadAction: NavOp { navigation.loading && !isChrome ? .stop : .reload }

  /// Attaches through `connector` and starts streaming.
  /// - Parameters:
  ///   - connector: The server's remote browsers.
  ///   - mode: View or control (`remoteBrowserMode(permissionLevel:)`).
  ///   - hostID: The session's host, when it has one.
  public func attach(
    using connector: any RemoteBrowserConnecting, mode: RemoteBrowserMode, hostID: String?
  ) {
    guard driver == nil else { return }
    let (stream, continuation) = AsyncStream<RemoteBrowserEvent>.makeStream()
    let listener = RemoteBrowserEventRelay(
      continuation: continuation, frames: isChrome ? startDecoding() : nil)
    let driver = connector.attach(
      sessionID: sessionID, tabID: tabID, mode: mode, hostID: hostID,
      listener: listener)
    wasAttached = false
    self.driver = driver
    events = Task { [weak self] in
      for await event in stream {
        self?.apply(event)
      }
    }
    applyViewport()
    driver.start()
    if streamInspectors > 0 { requestStreamStats(true) }
  }

  /// Only the next pending picture can be replaced. Control messages have their own queue.
  private func startDecoding() -> AsyncStream<PendingChromeFrame>.Continuation {
    let (frames, continuation) = AsyncStream<PendingChromeFrame>.makeStream(
      bufferingPolicy: .bufferingNewest(1))
    visibleSince = .now
    decoding = Task { [weak self] in
      var reportedError = false
      for await (received, frame) in frames {
        guard let start = self?.visibleSince, received >= start else { continue }
        do {
          guard let decoded = try await ChromePicture.decode(frame) else { continue }
          guard !Task.isCancelled, let self else { return }
          guard visibleSince == start else { continue }
          reportedError = false
          let resized = picture?.viewport != decoded.viewport
          picture = decoded
          renderer?.showPicture(decoded.image, resized)
        } catch {
          guard !Task.isCancelled else { return }
          guard self?.visibleSince == start else { continue }
          if !reportedError {
            Self.log.error("Unreadable Chrome image: \(error)")
            self?.show("Couldn’t display a Chrome frame. Waiting for the next one.")
            reportedError = true
          }
        }
      }
    }
    return continuation
  }

  private func clearChromePicture() {
    visibleSince = nil
    composition = nil
    picture = nil
    renderer?.showPicture(nil, false)
  }

  /// Acts on a page in this session without creating another video connection.
  func chromeTab(_ action: ChromeBrowserAction) {
    guard isChrome, canSendInput else { return }
    driver?.chromeTab(action: action)
  }

  /// The protocol v1.1 features the host offers (all off until it says).
  public var capabilities: RemoteBrowserCapabilities { snapshot.capabilities }

  /// Whether the remote viewport is this device's (Set Remote Size, Fit or Mobile Size) rather
  /// than the agent's.
  public var showsOwnViewport: Bool { snapshot.viewportScope == .control }

  /// The remote view's size changed (layout, rotation, split view, the keyboard). Modes that
  /// follow the view resize the remote after the size settles for 150 ms.
  /// - Parameters:
  ///   - size: The view's size, points.
  ///   - scale: The screen's pixels per point.
  public func viewChanged(size: CGSize, scale: Double) {
    guard size != viewSize || scale != screenScale else { return }
    viewSize = size
    screenScale = scale
    guard viewportMode.followsView else { return }
    pendingViewport?.cancel()
    pendingViewport = Task { [weak self] in
      do {
        try await Task.sleep(for: .milliseconds(150))
      } catch {
        return  // A newer size replaced this one.
      }
      self?.applyViewport()
    }
  }

  /// Tells the core which viewport this client wants while it holds control.
  private func applyViewport() {
    guard let driver else { return }
    // A mode that follows the view waits for its first layout.
    if viewportMode.followsView, viewSize.width <= 0 || viewSize.height <= 0 { return }
    let request: RemoteViewportRequest?
    if isChrome {
      request = remoteViewportMobile(
        viewWidth: viewSize.width, viewHeight: viewSize.height, screenScale: screenScale
      ).map { RemoteViewportRequest(viewport: $0, mobile: .off) }
    } else {
      request = viewportMode.request(viewSize: viewSize, screenScale: screenScale)
    }
    report { try driver.setViewport(request: request) }
  }

  /// Turns "Request Mobile Website" on or off in Mobile Size, reloading so the server sees the
  /// new user agent.
  /// - Parameter site: Request mobile websites.
  public func requestMobileWebsite(_ site: Bool) {
    guard case .mobile(let current) = viewportMode, current != site else { return }
    viewportMode = .mobile(site: site)
    navigate(.reload)
  }

  /// Stops streaming for good.
  public func detach() {
    clearStreamChange()
    driver?.stop()
    driver = nil
    events?.cancel()
    events = nil
    decoding?.cancel()
    decoding = nil
    if isChrome { clearChromePicture() }
  }

  /// Shows or hides the tab: hidden tabs get no video and keep navigation state.
  /// - Parameter visible: Visible.
  public func setVisible(_ visible: Bool) {
    if isChrome && visible != (visibleSince != nil) {
      if visible {
        visibleSince = .now
      } else {
        clearChromePicture()
      }
    }
    driver?.setVisible(visible: visible)
    if visible && !isChrome { driver?.requestKeyframe(reason: .flush) }
  }

  /// The app or window became visible: a waiting reconnect dials now.
  public func foreground() {
    driver?.foreground()
  }

  func retryConnection() { driver?.start() }

  /// Asks for a JPEG of the page.
  /// - Parameter kind: Still or thumbnail.
  public func requestStill(_ kind: StillKind) {
    driver?.requestStill(kind: kind)
  }

  func report(_ call: () throws -> Void) {
    do {
      try call()
    } catch let error as CoreError {
      show(error.remoteBrowserMessage)
    } catch {
      show(String(describing: error))
    }
  }

  /// Shows a notice for a few seconds.
  func show(_ message: String) {
    Self.log.notice("\(message, privacy: .public)")
    notice = message
    noticeExpiry?.cancel()
    noticeExpiry = Task { [weak self] in
      do {
        try await Task.sleep(for: .seconds(5))
      } catch {
        return  // A newer notice replaced it.
      }
      self?.notice = nil
    }
  }

}

extension RemoteBrowserStore {
  // MARK: Events

  private func apply(_ event: RemoteBrowserEvent) {
    switch event {
    case .state(let snapshot): apply(snapshot)
    case .video(let frame):
      renderer?.enqueue(frame)
      scheduleEdgeSample()
    case .still(let still):
      self.still = still
    case .closed(let reason):
      closedReason = reason
    case .notice(let notice):
      if notice.userFacing {
        clearStreamChange()
        show(notice.message)
      } else {
        Self.log.debug("remote browser: \(notice.message, privacy: .public)")
      }
    case .clipboard(_, let text):
      pasteboard.write(text)
    }
  }

  private func apply(_ snapshot: RemoteBrowserSnapshot) {
    if case .attached = snapshot.connection { wasAttached = true }
    if isChrome && self.snapshot.chrome?.selected != snapshot.chrome?.selected {
      composition = nil
    }
    self.snapshot = snapshot
    if !canSendInput { composition = nil }
    if let change = pendingStreamChange, !canSendInput || change.matches(snapshot.settings) {
      clearStreamChange()
    }
    if let url = snapshot.nav?.url, !url.isEmpty { lastURL = url }
  }

  private func rendererChanged(from old: RemoteVideoRenderer?) {
    guard let renderer, renderer !== old else { return }
    if isChrome {
      if let picture { renderer.showPicture(picture.image, true) }
      return
    }
    renderer.requestKeyframe = { [weak self] reason in
      self?.driver?.requestKeyframe(reason: reason)
    }
    driver?.requestKeyframe(reason: .flush)
  }

  private static let log = Logger(subsystem: "ai.omnigent.remote-browser", category: "store")

  // MARK: Chrome

  /// Zooms the page back out to fit (iOS local zoom).
  public func resetZoom() {
    zoomResets += 1
  }

  /// Samples the top edge 300 ms after video arrives, at most once per 300 ms, so the tint
  /// follows the page without reading every frame.
  private func scheduleEdgeSample() {
    #if os(iOS)
      guard edgeSample == nil else { return }
      edgeSample = Task { [weak self] in
        do {
          try await Task.sleep(for: .milliseconds(300))
        } catch {
          return  // Cancelled.
        }
        guard let self else { return }
        self.edgeSample = nil
        let sampled = self.renderer?.sampleTopEdge()
        switch (sampled, self.edgeColor) {
        case (nil, nil): break
        case (let new?, let old?) where new.isClose(to: old): break
        default: self.edgeColor = sampled
        }
      }
    #endif
  }

  // MARK: Edit

  /// Copies the page's selection to the local pasteboard (the text arrives asynchronously).
  public func copy() { edit(.copy) }

  /// Cuts the page's selection to the local pasteboard.
  public func cut() { edit(.cut) }

  /// Pastes the local pasteboard's text into the page.
  public func paste() {
    guard let text = pasteboard.read(), !text.isEmpty else {
      show("The pasteboard has no text to paste.")
      return
    }
    if isChrome {
      send(ImeInput(op: .commit, text: text, selection: nil, replacement: nil))
    } else {
      edit(.paste, text: text)
    }
  }

  /// Selects everything in the focused field or the page.
  public func selectAll() { edit(.selectAll) }

  /// Sends an edit command when this client holds control.
  /// - Parameters:
  ///   - command: The command.
  ///   - text: The text, for paste.
  public func edit(_ command: RemoteEditOp, text: String? = nil) {
    guard canSendInput, let driver else { return }
    report { try driver.edit(op: command, text: text) }
  }

  /// The fixture driver, when the store plays one (tests).
  var fixtureDriver: FixtureRemoteBrowserDriver? { driver as? FixtureRemoteBrowserDriver }

  /// Whether the edit commands are available: in control of a host that has them.
  public var canEdit: Bool { canSendInput && capabilities.edit }

  // MARK: Input

  /// Sends a pointer event when this client holds control.
  /// - Parameter input: The event.
  public func send(_ input: MouseInput) {
    guard canSendInput, let driver else { return }
    report { try driver.mouse(input: input) }
  }

  /// Sends a key event when this client holds control.
  /// - Parameter input: The event.
  public func send(_ input: KeyInput) {
    guard canSendInput, let driver else { return }
    report { try driver.key(input: input) }
  }

  /// Sends an input-method operation when this client holds control.
  /// - Parameter input: The operation.
  public func send(_ input: ImeInput) {
    guard canSendInput, let driver else { return }
    if isChrome {
      // The runner accepts committed text only. Native IMEs can finish without insertText.
      switch input.op {
      case .setComposition:
        composition = input.text
        return
      case .finish:
        guard let text = composition else { return }
        composition = nil
        send(ImeInput(op: .commit, text: text, selection: nil, replacement: nil))
        return
      case .cancel:
        composition = nil
        return
      case .commit:
        composition = nil
      }
    }
    report { try driver.ime(input: input) }
  }

  /// Sends a touch point when this client holds control.
  /// - Parameter input: The touch.
  public func send(_ input: TouchInput) {
    guard canSendInput, let driver else { return }
    report { try driver.touch(input: input) }
  }

  /// Loads what was typed in the address field: a URL, or a search.
  /// - Parameter text: The field's text.
  /// - Returns: Whether anything was loaded (empty text loads nothing).
  @discardableResult
  public func submitAddress(_ text: String) -> Bool {
    if isChrome && !canSendInput { return false }
    guard let input = BrowserOmnibox.interpret(text, searchEngine: searchEngine), let driver
    else { return false }
    report { try driver.nav(op: .navigate, url: input.url.absoluteString) }
    return true
  }

  /// Back, forward, reload or stop.
  /// - Parameter command: The command.
  public func navigate(_ command: NavOp) {
    guard let driver else { return }
    report { try driver.nav(op: command, url: nil) }
  }

  /// Takes control from the agent.
  public func takeControl() {
    driver?.takeControl()
  }

  /// Hands control back to the agent.
  public func releaseControl() {
    driver?.releaseControl()
  }
}

enum RemoteStreamChange: Equatable {
  case frameRate(UInt32)
  case quality(StreamQuality)
  case scale(Double)
  case codec(StreamCodec)

  func matches(_ settings: RemoteBrowserSettings?) -> Bool {
    guard let settings else { return false }
    switch self {
    case .frameRate(let fps): return fps == settings.maxFps
    case .quality(let quality): return quality == settings.quality
    case .scale(let scale): return scale == settings.scale
    case .codec(let codec): return codec == settings.codec
    }
  }

  func update(for snapshot: RemoteBrowserSnapshot) -> RemoteBrowserSettingsUpdate? {
    var update = RemoteBrowserSettingsUpdate(
      maxFps: nil, quality: nil, scale: nil, codec: nil, stats: nil)
    switch self {
    case .frameRate(let fps):
      guard (1...60).contains(fps) else { return nil }
      update.maxFps = fps
    case .quality(let quality):
      update.quality = quality
    case .scale(let scale):
      guard (0.25...1).contains(scale), snapshot.settings?.codec != .jpeg else { return nil }
      update.scale = scale
    case .codec(let codec):
      guard snapshot.offeredCodecs.contains(codec) else { return nil }
      update.codec = codec
    }
    return update
  }
}

extension RemoteBrowserSnapshot {
  var offeredCodecs: [StreamCodec] {
    var choices: [StreamCodec] = [.auto]
    if codecs.contains("h264") { choices.append(.h264) }
    if codecs.contains("jpeg") { choices.append(.jpeg) }
    return choices
  }
}

extension RemoteBrowserStore {
  var liveStreamSettings: RemoteBrowserSettings? {
    guard case .attached = snapshot.connection, driver != nil else { return nil }
    return snapshot.settings
  }

  func changeStream(_ change: RemoteStreamChange) {
    guard canSendInput, pendingStreamChange == nil, let settings = liveStreamSettings,
      !change.matches(settings), let update = change.update(for: snapshot), let driver
    else { return }
    pendingStreamChange = change
    driver.updateSettings(update: update)
    streamChangeExpiry = Task { [weak self] in
      do {
        try await Task.sleep(for: .seconds(5))
      } catch {
        return
      }
      self?.clearStreamChange()
      self?.show("The host did not confirm the video setting. Try again.")
    }
  }

  private func clearStreamChange() {
    streamChangeExpiry?.cancel()
    streamChangeExpiry = nil
    if pendingStreamChange != nil { pendingStreamChange = nil }
  }

  /// Each open inspector shares the current connection's statistics subscription.
  func inspectStream(_ visible: Bool) {
    let previous = streamInspectors
    streamInspectors = max(0, previous + (visible ? 1 : -1))
    if (previous == 0) != (streamInspectors == 0) { requestStreamStats(streamInspectors > 0) }
  }

  private func requestStreamStats(_ enabled: Bool) {
    driver?.updateSettings(
      update: RemoteBrowserSettingsUpdate(
        maxFps: nil, quality: nil, scale: nil, codec: nil, stats: enabled))
  }
}

/// One listener callback, carried to the main actor in order.
nonisolated enum RemoteBrowserEvent: Sendable {
  case state(RemoteBrowserSnapshot)
  case video(VideoFrame)
  case still(StillImage)
  case closed(RemoteTabClosedReason?)
  case notice(RemoteBrowserNotice)
  case clipboard(RemoteEditOp, String)
}

/// The listener the core calls on its threads; it only enqueues.
nonisolated final class RemoteBrowserEventRelay: RemoteBrowserListener {
  private let continuation: AsyncStream<RemoteBrowserEvent>.Continuation
  private let frames: AsyncStream<PendingChromeFrame>.Continuation?

  init(
    continuation: AsyncStream<RemoteBrowserEvent>.Continuation,
    frames: AsyncStream<PendingChromeFrame>.Continuation?
  ) {
    self.continuation = continuation
    self.frames = frames
  }

  deinit {
    continuation.finish()
    frames?.finish()
  }

  func onChromeFrame(frame: ChromeBrowserFrame) { frames?.yield((.now, frame)) }
  func onState(snapshot: RemoteBrowserSnapshot) { continuation.yield(.state(snapshot)) }
  func onVideo(frame: VideoFrame) { continuation.yield(.video(frame)) }
  func onStill(still: StillImage) { continuation.yield(.still(still)) }
  func onClosed(reason: RemoteTabClosedReason?) { continuation.yield(.closed(reason)) }
  func onNotice(notice: RemoteBrowserNotice) { continuation.yield(.notice(notice)) }
  func onClipboard(op operation: RemoteEditOp, text: String) {
    continuation.yield(.clipboard(operation, text))
  }
}

/// What a remote browser tab saves so it can show its last page before it reattaches, and
/// reopen it once it ended.
nonisolated public struct RemoteBrowserTabRecord: Codable, Hashable, Sendable {
  /// The last URL.
  public var url: String
  /// The profile.
  public var profile: String

  /// Creates a record.
  /// - Parameters:
  ///   - url: Last URL.
  ///   - profile: Profile.
  public init(url: String, profile: String) {
    self.url = url
    self.profile = profile
  }

  /// Encodes the record for a tab's opaque restore state.
  /// - Returns: JSON.
  /// - Throws: An encoding error.
  public func encoded() throws -> Data {
    try JSONEncoder().encode(self)
  }

  /// Decodes a tab's restore state.
  /// - Parameter data: JSON from ``encoded()``.
  /// - Throws: A decoding error.
  public init(decoding data: Data) throws {
    self = try JSONDecoder().decode(Self.self, from: data)
  }
}

/// A connection's remote browser tabs: one live ``RemoteBrowserStore`` per open tab, kept while
/// the tab exists so switching tabs keeps the stream, plus profiles and tab creation.
@Observable
public final class RemoteBrowserTabs {
  /// A stable local tab key outside the host's namespace of per-page identifiers.
  public nonisolated static let chromeTabID = "session:chrome"
  /// Private SSH viewers must never reconnect through a server browser endpoint.
  public nonisolated static let sandboxTabID = "session:sandbox-chrome"

  /// Session-scoped Chrome viewers share the same tab controls.
  public nonisolated static func isChromeTab(_ id: String) -> Bool {
    id == chromeTabID || id == sandboxTabID
  }

  /// The server's remote browsers.
  public let connector: any RemoteBrowserConnecting
  /// Profiles per session, once read.
  public private(set) var profiles: [String: [RemoteBrowserProfile]] = [:]
  /// The last failure of a create or profile read.
  public private(set) var lastError: String?
  /// Protocol for new tabs. An open tab retains its own protocol.
  public var backend: RemoteBrowserBackend?
  /// Whether to offer remote tabs in new-tab menus.
  public var offered: Bool {
    get { backend != nil }
    set { backend = newValue ? backend ?? .hostedTab : nil }
  }
  // Observed, so tab titles update once a restored tab's store exists.
  private var stores: [String: RemoteBrowserStore] = [:]

  /// Creates the registry.
  /// - Parameters:
  ///   - connector: The server's remote browsers.
  ///   - offered: Whether the new-tab menus offer remote tabs until the server is asked.
  public init(connector: any RemoteBrowserConnecting, offered: Bool = true) {
    self.connector = connector
    backend = offered ? .hostedTab : nil
  }

  /// The live store for a tab, created on first use; attach it with ``attach(_:mode:hostID:)``.
  /// - Parameters:
  ///   - sessionID: The session.
  ///   - tabID: The host's tab id.
  ///   - record: The tab's saved state, shown until the host reports its own.
  /// - Returns: The store.
  public func store(sessionID: String, tabID: String, record: RemoteBrowserTabRecord?)
    -> RemoteBrowserStore
  {
    let key = Self.key(sessionID, tabID)
    if let store = stores[key] { return store }
    let store = RemoteBrowserStore(
      sessionID: sessionID, tabID: tabID, lastURL: record?.url ?? "",
      profile: record?.profile ?? "default")
    stores[key] = store
    return store
  }

  /// Attaches a store through this registry's connector (once).
  /// - Parameters:
  ///   - store: The store.
  ///   - mode: View or control, from the session's permission level.
  ///   - hostID: The session's host.
  public func attach(_ store: RemoteBrowserStore, mode: RemoteBrowserMode, hostID: String?) {
    store.attach(using: connector, mode: mode, hostID: hostID)
  }

  /// The live store for a tab, if it was attached.
  /// - Parameters:
  ///   - sessionID: The session.
  ///   - tabID: The tab.
  /// - Returns: The store.
  public func existingStore(sessionID: String, tabID: String) -> RemoteBrowserStore? {
    stores[Self.key(sessionID, tabID)]
  }

  /// Reads a session's profiles into ``profiles``.
  /// - Parameter sessionID: The session.
  public func loadProfiles(sessionID: String) async {
    guard backend != .chrome else { return }
    do {
      profiles[sessionID] = try await connector.profiles(sessionID: sessionID)
    } catch let error as CoreError {
      lastError = error.remoteBrowserMessage
    } catch {
      lastError = String(describing: error)
    }
  }

  /// Creates a remote tab.
  /// - Parameters:
  ///   - sessionID: The session.
  ///   - url: The first page.
  ///   - profile: The profile.
  /// - Returns: The tab and its record, or `nil` with ``lastError`` set.
  public func open(sessionID: String, url: String?, profile: String?) async
    -> (tab: RemoteBrowserTab, record: RemoteBrowserTabRecord)?
  {
    do {
      let tab = try await connector.createTab(sessionID: sessionID, url: url, profile: profile)
      lastError = nil
      return (tab, RemoteBrowserTabRecord(url: tab.url, profile: tab.profile))
    } catch let error as CoreError {
      lastError = error.remoteBrowserMessage
      return nil
    } catch {
      lastError = String(describing: error)
      return nil
    }
  }

  /// Detaches a tab's store and closes the remote tab, unless it already ended.
  /// - Parameters:
  ///   - sessionID: The session.
  ///   - tabID: The tab.
  /// - Throws: The connector's error; the local store is detached either way.
  public func close(sessionID: String, tabID: String) async throws {
    let store = stores.removeValue(forKey: Self.key(sessionID, tabID))
    store?.detach()
    guard !Self.isChromeTab(tabID), store?.isEnded != true else { return }
    try await connector.closeTab(sessionID: sessionID, tabID: tabID)
  }

  /// Detaches a tab's store but keeps the remote tab (the local tab moved to another window).
  /// - Parameters:
  ///   - sessionID: The session.
  ///   - tabID: The tab.
  public func detach(sessionID: String, tabID: String) {
    stores.removeValue(forKey: Self.key(sessionID, tabID))?.detach()
  }

  /// Detaches every store (the window closed); remote tabs stay open.
  public func detachAll() {
    for store in stores.values { store.detach() }
    stores.removeAll()
  }

  private static func key(_ sessionID: String, _ tabID: String) -> String {
    "\(sessionID)/\(tabID)"
  }
}

/// The local pasteboard the remote page copies to and pastes from (the remote machine's
/// clipboard is never used; design doc section 16.5).
public protocol RemotePasteboard: AnyObject {
  /// Replaces the pasteboard's contents with text.
  /// - Parameter text: The text.
  func write(_ text: String)
  /// The pasteboard's text, if it has any. Read only in response to a user's Paste.
  func read() -> String?
}

/// The system's general pasteboard.
public final class SystemPasteboard: RemotePasteboard {
  /// Creates the wrapper.
  public init() {}

  /// Replaces the general pasteboard's contents.
  public func write(_ text: String) {
    #if os(macOS)
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(text, forType: .string)
    #else
      UIPasteboard.general.string = text
    #endif
  }

  /// The general pasteboard's text.
  public func read() -> String? {
    #if os(macOS)
      NSPasteboard.general.string(forType: .string)
    #else
      UIPasteboard.general.string
    #endif
  }
}
