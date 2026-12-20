public import CoreGraphics
import Foundation
public import Observation
public import OmnigentBrowser
public import OmnigentCoreFFI
import os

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
}
