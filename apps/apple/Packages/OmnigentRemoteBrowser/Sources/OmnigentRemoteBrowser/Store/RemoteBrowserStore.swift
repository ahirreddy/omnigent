public import CoreGraphics
public import Foundation
public import Observation
public import OmnigentBrowser
public import OmnigentCoreFFI
import OmnigentPlatform
import os

typealias PendingChromeFrame = (received: ContinuousClock.Instant, frame: ChromeBrowserFrame)
/// One remote tab's live state over the core's driver.
@Observable public final class RemoteBrowserStore {
  /// The session the tab belongs to.
  public let sessionID: String
  /// The host's tab id.
  public let tabID: String
  /// Whether this tab streams the session's headless Chrome.
  public var isChrome: Bool { RemoteBrowserTabs.isChromeTab(tabID) }
  /// The latest snapshot.
  public private(set) var snapshot: RemoteBrowserSnapshot
  @ObservationIgnored private(set) var wasAttached = false
  /// Whether a reconnect on an already-attached stream has lasted past the grace window.
  private(set) var reconnectVisible = false
  @ObservationIgnored private var reconnectGrace: Task<Void, Never>?
  @ObservationIgnored private(set) var lastAttachedControl: RemoteControlStatus?
  /// The latest JPEG still or thumbnail.
  public private(set) var still: StillImage?
  /// The latest notice the user can act on, shown for a few seconds.
  public private(set) var notice: String?
  /// How the remote viewport follows this view while this client holds control; saved per device.
  public var viewportMode: RemoteViewportMode {
    didSet {
      guard viewportMode != oldValue else { return }
      do { try RemoteViewportModeDefaults.save(viewportMode) } catch { Self.log.error("Could not save the viewport mode: \(error)") }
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
  var zoomResets = 0
  /// The colour along the page's top edge when it is uniform, sampled from the video.
  public internal(set) var edgeColor: RemoteEdgeColor?
  /// Receives video; the view's renderer while it is on screen.
  @ObservationIgnored public weak var renderer: RemoteVideoRenderer? { didSet { rendererChanged(from: oldValue) } }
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
  private static let log = Logger(subsystem: "ai.omnigent.remote-browser", category: "store")
  /// Creates a store, not yet attached.
  public init(sessionID: String, tabID: String, lastURL: String = "", profile: String = "default") {
    (self.sessionID, self.tabID, self.lastURL) = (sessionID, tabID, lastURL)
    (snapshot, viewportMode) = (.initial(url: lastURL, profile: profile), RemoteBrowserTabs.isChromeTab(tabID) ? .fitWindow : RemoteViewportModeDefaults.load())
  }
  /// The navigation state; until the host reports a URL, the last known one.
  public var navigation: RemoteBrowserNav {
    var nav = snapshot.nav ?? RemoteBrowserNav(url: "", title: "", loading: false, progress: 1, canGoBack: false, canGoForward: false, faviconUrl: nil)
    if nav.url.isEmpty { nav.url = lastURL }
    return nav
  }
  /// The profile.
  public var profile: String { snapshot.profile ?? "default" }
  /// Whether the remote tab is gone.
  public var isEnded: Bool { snapshot.isEnded }
  /// Whether this client may send input: attached for control and holding it.
  public var canSendInput: Bool { if case .attached(.control) = snapshot.connection { snapshot.control?.holder == .this } else { false } }
  /// The protocol v1.1 features the host offers (all off until it says).
  public var capabilities: RemoteBrowserCapabilities { snapshot.capabilities }
  /// Whether the edit commands are available: in control of a host that has them.
  public var canEdit: Bool { canSendInput && capabilities.edit }
  var navigationDisabled: Bool { isEnded || (isChrome && !canSendInput) }
  var loadAction: NavOp { navigation.loading && !isChrome ? .stop : .reload }
  var liveStreamSettings: RemoteBrowserSettings? { if case .attached = snapshot.connection, driver != nil { snapshot.settings } else { nil } }
  private func after(_ delay: Duration, _ body: @escaping @MainActor (RemoteBrowserStore) -> Void) -> Task<Void, Never> {
    Task { [weak self] in if (try? await Task.sleep(for: delay)) != nil, let self { body(self) } }
  }
  /// Attaches through `connector` and starts streaming.
  public func attach(using connector: any RemoteBrowserConnecting, mode: RemoteBrowserMode, hostID: String?) {
    guard driver == nil else { return }
    let (stream, cont) = AsyncStream<RemoteBrowserEvent>.makeStream()
    let listener = RemoteBrowserEventRelay(continuation: cont, frames: isChrome ? startDecoding() : nil)
    (wasAttached, driver) = (false, connector.attach(sessionID: sessionID, tabID: tabID, mode: mode, hostID: hostID, listener: listener))
    events = Task { [weak self] in for await event in stream { self?.apply(event) } }
    applyViewport()
    driver?.start()
    if streamInspectors > 0 { requestStreamStats(true) }
  }
  private func startDecoding() -> AsyncStream<PendingChromeFrame>.Continuation {
    let (frames, cont) = AsyncStream<PendingChromeFrame>.makeStream(bufferingPolicy: .bufferingNewest(1))
    visibleSince = .now
    decoding = Task { [weak self] in
      var reported = false
      for await (received, frame) in frames {
        guard let start = self?.visibleSince, received >= start else { continue }
        do {
          guard let decoded = try await ChromePicture.decode(frame) else { continue }
          guard !Task.isCancelled, let self else { return }
          guard visibleSince == start else { continue }
          reported = false
          let resized = picture?.viewport != decoded.viewport
          picture = decoded
          renderer?.showPicture(decoded.image, resized)
        } catch {
          guard !Task.isCancelled else { return }
          guard self?.visibleSince == start, !reported else { continue }
          Self.log.error("Unreadable Chrome image: \(error)")
          self?.show("Couldn’t display a Chrome frame. Waiting for the next one.")
          reported = true
        }
      }
    }
    return cont
  }
  private func clearChromePicture() {
    (visibleSince, composition, picture) = (nil, nil, nil)
    renderer?.showPicture(nil, false)
  }
  func chromeTab(_ action: ChromeBrowserAction) { if isChrome && canSendInput { driver?.chromeTab(action: action) } }
  /// Updates the remote view's size and debounces resizes for modes that follow the view.
  public func viewChanged(size: CGSize, scale: Double) {
    guard size != viewSize || scale != screenScale else { return }
    (viewSize, screenScale) = (size, scale)
    guard viewportMode.followsView else { return }
    pendingViewport?.cancel()
    pendingViewport = after(.milliseconds(150)) { $0.applyViewport() }
  }
  private func applyViewport() {
    guard let driver, !(viewportMode.followsView && (viewSize.width <= 0 || viewSize.height <= 0)) else { return }
    let req = isChrome
      ? remoteViewportMobile(viewWidth: viewSize.width, viewHeight: viewSize.height, screenScale: screenScale).map { RemoteViewportRequest(viewport: $0, mobile: .off) }
      : viewportMode.request(viewSize: viewSize, screenScale: screenScale)
    report { try driver.setViewport(request: req) }
  }
  /// Toggles "Request Mobile Website" in Mobile Size and reloads with the updated user agent.
  public func requestMobileWebsite(_ site: Bool) {
    guard case .mobile(let current) = viewportMode, current != site else { return }
    viewportMode = .mobile(site: site)
    navigate(.reload)
  }
  /// Stops streaming for good.
  public func detach() {
    clearStreamChange()
    reconnectGrace?.cancel()
    (reconnectGrace, reconnectVisible, lastAttachedControl) = (nil, false, nil)
    driver?.stop()
    events?.cancel()
    decoding?.cancel()
    (driver, events, decoding) = (nil, nil, nil)
    if isChrome { clearChromePicture() }
  }
  /// Shows or hides the tab: hidden tabs get no video and keep navigation state.
  public func setVisible(_ visible: Bool) {
    if isChrome && visible != (visibleSince != nil) {
      if visible {
        visibleSince = .now
      } else {
        // Keep the last rendered Chrome frame visible across session switches until a fresh frame arrives.
        (visibleSince, composition) = (nil, nil)
      }
    }
    driver?.setVisible(visible: visible)
    if visible && !isChrome { driver?.requestKeyframe(reason: .flush) }
  }
  /// The app or window became visible: a waiting reconnect dials now.
  public func foreground() { driver?.foreground() }
  func retryConnection() { driver?.start() }
  /// Asks for a JPEG still or thumbnail of the page.
  public func requestStill(_ kind: StillKind) { driver?.requestStill(kind: kind) }
  /// Zooms the page back out to fit (iOS local zoom).
  public func resetZoom() { zoomResets += 1 }
  /// Copies the page's selection to the local pasteboard (the text arrives asynchronously).
  public func copy() { edit(.copy) }
  /// Cuts the page's selection to the local pasteboard.
  public func cut() { edit(.cut) }
  /// Selects everything in the focused field or the page.
  public func selectAll() { edit(.selectAll) }
  /// Sends an edit command when this client holds control.
  public func edit(_ command: RemoteEditOp, text: String? = nil) { sendControlled { try $0.edit(op: command, text: text) } }
  /// Sends a pointer event when this client holds control.
  public func send(_ input: MouseInput) { sendControlled { try $0.mouse(input: input) } }
  /// Sends a key event when this client holds control.
  public func send(_ input: KeyInput) { sendControlled { try $0.key(input: input) } }
  /// Sends a touch point when this client holds control.
  public func send(_ input: TouchInput) { sendControlled { try $0.touch(input: input) } }
  /// Takes control from the agent.
  public func takeControl() { driver?.takeControl() }
  /// Hands control back to the agent.
  public func releaseControl() { driver?.releaseControl() }
  /// Pastes the local pasteboard's text into the page.
  public func paste() {
    guard let text = pasteboard.read(), !text.isEmpty else {
      show("The pasteboard has no text to paste.")
      return
    }
    if isChrome { send(ImeInput(op: .commit, text: text, selection: nil, replacement: nil)) } else { edit(.paste, text: text) }
  }
  /// Sends an input-method operation when this client holds control.
  public func send(_ input: ImeInput) {
    guard canSendInput, let driver else { return }
    if isChrome {
      switch input.op {
      case .setComposition:
        composition = input.text
        return
      case .finish:
        if let text = exchange(&composition, nil) { send(ImeInput(op: .commit, text: text, selection: nil, replacement: nil)) }
        return
      case .cancel:
        composition = nil
        return
      case .commit: composition = nil
      }
    }
    report { try driver.ime(input: input) }
  }
  /// Loads a URL or search query from the address field; returns whether anything was loaded.
  @discardableResult public func submitAddress(_ text: String) -> Bool {
    guard !(isChrome && !canSendInput), let input = BrowserOmnibox.interpret(text, searchEngine: searchEngine), let driver else { return false }
    report { try driver.nav(op: .navigate, url: input.url.absoluteString) }
    return true
  }
  /// Back, forward, reload or stop.
  public func navigate(_ command: NavOp) { if let driver { report { try driver.nav(op: command, url: nil) } } }
  func report(_ call: () throws -> Void) { do { try call() } catch { show(remoteErrorMessage(error)) } }
  func show(_ message: String) {
    Self.log.notice("\(message, privacy: .public)")
    notice = message
    noticeExpiry?.cancel()
    noticeExpiry = after(.seconds(5)) { $0.notice = nil }
  }
  private func sendControlled(_ call: (any RemoteBrowserDriverProtocol) throws -> Void) { if canSendInput, let driver { report { try call(driver) } } }
  private func apply(_ event: RemoteBrowserEvent) {
    switch event {
    case .state(let next): applyState(next)
    case .video(let frame):
      renderer?.enqueue(frame)
      scheduleEdgeSample()
    case .still(let still): self.still = still
    case .closed(let reason): closedReason = reason
    case .notice(let notice):
      if notice.userFacing {
        clearStreamChange()
        show(notice.message)
      } else { Self.log.debug("remote browser: \(notice.message, privacy: .public)") }
    case .clipboard(_, let text): pasteboard.write(text)
    }
  }
  private func applyState(_ next: RemoteBrowserSnapshot) {
    if case .attached = next.connection {
      wasAttached = true
      reconnectGrace?.cancel()
      (reconnectGrace, reconnectVisible) = (nil, false)
      lastAttachedControl = RemoteControlStatus(connection: next.connection, control: next.control)
    } else if wasAttached, isTransientReconnect(next.connection) {
      if !reconnectVisible, reconnectGrace == nil {
        reconnectGrace = after(HostReconnectNotice.gracePeriod) {
          $0.reconnectVisible = true
          $0.reconnectGrace = nil
        }
      }
    } else {
      reconnectGrace?.cancel()
      (reconnectGrace, reconnectVisible, lastAttachedControl) = (nil, false, nil)
    }
    if isChrome && snapshot.chrome?.selected != next.chrome?.selected { composition = nil }
    snapshot = next
    if !canSendInput { composition = nil }
    if let change = pendingStreamChange, !canSendInput || change.matches(next.settings) { clearStreamChange() }
    if let url = next.nav?.url, !url.isEmpty { lastURL = url }
  }
  func isTransientReconnect(_ connection: RemoteBrowserConnection) -> Bool {
    switch connection {
    case .reconnecting, .connecting: true
    default: false
    }
  }
  private func rendererChanged(from old: RemoteVideoRenderer?) {
    guard let renderer, renderer !== old else { return }
    if isChrome {
      if let picture { renderer.showPicture(picture.image, true) }
      return
    }
    renderer.requestKeyframe = { [weak self] in self?.driver?.requestKeyframe(reason: $0) }
    driver?.requestKeyframe(reason: .flush)
  }
  private func scheduleEdgeSample() {
    #if os(iOS)
      guard edgeSample == nil else { return }
      edgeSample = after(.milliseconds(300)) { store in
        store.edgeSample = nil
        let sampled = store.renderer?.sampleTopEdge()
        if let new = sampled, let old = store.edgeColor, new.isClose(to: old) { return }
        if sampled != nil || store.edgeColor != nil { store.edgeColor = sampled }
      }
    #endif
  }
  func changeStream(_ change: RemoteStreamChange) {
    guard canSendInput, pendingStreamChange == nil, let settings = liveStreamSettings,
      !change.matches(settings), let update = change.update(for: snapshot), let driver else { return }
    pendingStreamChange = change
    driver.updateSettings(update: update)
    streamChangeExpiry = after(.seconds(5)) {
      $0.clearStreamChange()
      $0.show("The host did not confirm the video setting. Try again.")
    }
  }
  private func clearStreamChange() {
    exchange(&streamChangeExpiry, nil)?.cancel()
    if pendingStreamChange != nil { pendingStreamChange = nil }
  }
  func inspectStream(_ visible: Bool) {
    let prev = streamInspectors
    streamInspectors = max(0, prev + (visible ? 1 : -1))
    if (prev == 0) != (streamInspectors == 0) { requestStreamStats(streamInspectors > 0) }
  }
  private func requestStreamStats(_ enabled: Bool) {
    driver?.updateSettings(update: RemoteBrowserSettingsUpdate(maxFps: nil, quality: nil, scale: nil, codec: nil, stats: enabled))
  }
}
enum RemoteStreamChange: Equatable {
  case frameRate(UInt32)
  case quality(StreamQuality)
  case scale(Double)
  case codec(StreamCodec)
  func matches(_ settings: RemoteBrowserSettings?) -> Bool {
    guard let settings else { return false }
    return switch self {
    case .frameRate(let fps): fps == settings.maxFps
    case .quality(let quality): quality == settings.quality
    case .scale(let scale): scale == settings.scale
    case .codec(let codec): codec == settings.codec
    }
  }
  func update(for snapshot: RemoteBrowserSnapshot) -> RemoteBrowserSettingsUpdate? {
    var update = RemoteBrowserSettingsUpdate(maxFps: nil, quality: nil, scale: nil, codec: nil, stats: nil)
    switch self {
    case .frameRate(let fps):
      guard (1...60).contains(fps) else { return nil }
      update.maxFps = fps
    case .quality(let quality): update.quality = quality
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
extension RemoteBrowserSnapshot { var offeredCodecs: [StreamCodec] { [.auto] + (codecs.contains("h264") ? [.h264] : []) + (codecs.contains("jpeg") ? [.jpeg] : []) } }
nonisolated enum RemoteBrowserEvent: Sendable {
  case state(RemoteBrowserSnapshot)
  case video(VideoFrame)
  case still(StillImage)
  case closed(RemoteTabClosedReason?)
  case notice(RemoteBrowserNotice)
  case clipboard(RemoteEditOp, String)
}
nonisolated final class RemoteBrowserEventRelay: RemoteBrowserListener {
  private let continuation: AsyncStream<RemoteBrowserEvent>.Continuation
  private let frames: AsyncStream<PendingChromeFrame>.Continuation?
  init(continuation: AsyncStream<RemoteBrowserEvent>.Continuation, frames: AsyncStream<PendingChromeFrame>.Continuation?) { (self.continuation, self.frames) = (continuation, frames) }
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
  func onClipboard(op operation: RemoteEditOp, text: String) { continuation.yield(.clipboard(operation, text)) }
}
/// What a remote browser tab saves so it can show its last page before it reattaches.
nonisolated public struct RemoteBrowserTabRecord: Codable, Hashable, Sendable {
  /// The last URL.
  public var url: String
  /// The profile.
  public var profile: String
  /// Creates a tab restore record.
  public init(url: String, profile: String) { (self.url, self.profile) = (url, profile) }
  /// Encodes the record as JSON for a tab's opaque restore state.
  public func encoded() throws -> Data { try JSONEncoder().encode(self) }
  /// Decodes a tab's restore state from JSON produced by ``encoded()``.
  public init(decoding data: Data) throws { self = try JSONDecoder().decode(Self.self, from: data) }
}
/// A connection's remote browser tabs.
@Observable public final class RemoteBrowserTabs {
  /// A stable local tab key outside the host's namespace of per-page identifiers.
  public nonisolated static let chromeTabID = "session:chrome"
  /// Private SSH viewers must never reconnect through a server browser endpoint.
  public nonisolated static let sandboxTabID = "session:sandbox-chrome"
  /// Session-scoped Chrome viewers share the same tab controls.
  public nonisolated static func isChromeTab(_ id: String) -> Bool { id == chromeTabID || id == sandboxTabID }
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
  private var stores: [String: RemoteBrowserStore] = [:]
  /// Creates the registry.
  public init(connector: any RemoteBrowserConnecting, offered: Bool = true) { (self.connector, backend) = (connector, offered ? .hostedTab : nil) }
  /// The live store for a tab, created on first use; attach it with ``attach(_:mode:hostID:)``.
  public func store(sessionID: String, tabID: String, record: RemoteBrowserTabRecord?) -> RemoteBrowserStore {
    let key = "\(sessionID)/\(tabID)"
    if let store = stores[key] { return store }
    let store = RemoteBrowserStore(sessionID: sessionID, tabID: tabID, lastURL: record?.url ?? "", profile: record?.profile ?? "default")
    stores[key] = store
    return store
  }
  /// Attaches a store through this registry's connector (once).
  public func attach(_ store: RemoteBrowserStore, mode: RemoteBrowserMode, hostID: String?) { store.attach(using: connector, mode: mode, hostID: hostID) }
  /// The live store for a tab, if it was attached.
  public func existingStore(sessionID: String, tabID: String) -> RemoteBrowserStore? { stores["\(sessionID)/\(tabID)"] }
  /// Reads a session's profiles into ``profiles``.
  public func loadProfiles(sessionID: String) async {
    guard backend != .chrome else { return }
    do { profiles[sessionID] = try await connector.profiles(sessionID: sessionID) } catch { lastError = remoteErrorMessage(error) }
  }
  /// Creates a remote tab, or returns `nil` with ``lastError`` set.
  public func open(sessionID: String, url: String?, profile: String?) async -> (tab: RemoteBrowserTab, record: RemoteBrowserTabRecord)? {
    do {
      let tab = try await connector.createTab(sessionID: sessionID, url: url, profile: profile)
      lastError = nil
      return (tab, RemoteBrowserTabRecord(url: tab.url, profile: tab.profile))
    } catch {
      lastError = remoteErrorMessage(error)
      return nil
    }
  }
  /// Detaches a tab's store and closes the remote tab, unless it already ended.
  public func close(sessionID: String, tabID: String) async throws {
    let store = stores.removeValue(forKey: "\(sessionID)/\(tabID)")
    store?.detach()
    if !Self.isChromeTab(tabID), store?.isEnded != true { try await connector.closeTab(sessionID: sessionID, tabID: tabID) }
  }
  /// Detaches a tab's store but keeps the remote tab (the local tab moved to another window).
  public func detach(sessionID: String, tabID: String) { stores.removeValue(forKey: "\(sessionID)/\(tabID)")?.detach() }
  /// Detaches every store (the window closed); remote tabs stay open.
  public func detachAll() { for store in exchange(&stores, [:]).values { store.detach() } }
}
private func remoteErrorMessage(_ error: any Error) -> String { (error as? CoreError)?.remoteBrowserMessage ?? String(describing: error) }
/// The local pasteboard the remote page copies to and pastes from.
public protocol RemotePasteboard: AnyObject {
  func write(_ text: String)
  func read() -> String?
}
/// The system's general pasteboard.
public final class SystemPasteboard: RemotePasteboard {
  /// Creates the wrapper.
  public init() {}
  /// Replaces the general pasteboard's contents.
  public func write(_ text: String) { Pasteboard.copy(text) }
  /// The general pasteboard's text.
  public func read() -> String? { Pasteboard.string }
}
