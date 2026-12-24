public import Foundation
internal import os
internal import WebKit

#if os(macOS)
  internal import AppKit
#else
  internal import UIKit
#endif

/// The OS-provided web engine, currently WKWebView. Persistent profiles map to
/// `WKWebsiteDataStore(forIdentifier:)`, so each server gets its own cookies and storage.
public final class SystemBrowserEngine: BrowserEngine {
  /// Always `.system`.
  public let kind = BrowserEngineKind.system
  private var ephemeralStores: [String: WKWebsiteDataStore] = [:]

  /// Creates the engine, removing data stores of profiles deleted while they were in use.
  public init() {
    Task { await Self.removeQueuedStores() }
  }

  /// See `BrowserEngine.makeTab(profile:initialURL:)`.
  public func makeTab(profile: BrowserProfile, initialURL: URL?) throws(BrowserError)
    -> any BrowserTab
  {
    let tab = SystemBrowserTab(profile: profile, dataStore: dataStore(for: profile))
    if let initialURL {
      tab.load(initialURL)
    }
    return tab
  }

  func forgetEphemeralStore(_ profile: BrowserProfile) {
    ephemeralStores[profile.identifier] = nil
  }

  func dataStore(for profile: BrowserProfile) -> WKWebsiteDataStore {
    switch profile.persistence {
    case .persistent:
      return WKWebsiteDataStore(forIdentifier: profile.dataStoreIdentifier)
    case .ephemeral:
      if let store = ephemeralStores[profile.identifier] {
        return store
      }
      let store = WKWebsiteDataStore.nonPersistent()
      ephemeralStores[profile.identifier] = store
      return store
    }
  }
}

final class SystemBrowserTab: NSObject, BrowserTab {
  let engineKind = BrowserEngineKind.system
  let profile: BrowserProfile
  let state = BrowserTabState()
  let webView: WKWebView
  private var observations: [NSKeyValueObservation] = []
  weak var delegate: (any BrowserTabDelegate)?
  /// Hosts whose certificate error the user chose to proceed past, for this tab's session.
  var certificateExceptions: Set<String> = []
  /// Downloads in flight, retained until they finish.
  var downloadTrackers: [ObjectIdentifier: SystemDownloadTracker] = [:]
  /// Frames the bridge script runs in, by the script's frame ID.
  var bridgeFrames: [String: WKFrameInfo] = [:]
  /// Whether each frame has audible media.
  var audibleFrames: [String: Bool] = [:]
  private(set) lazy var agentInput: any BrowserAgentInput = SystemAgentInput(tab: self)

  var popupPolicy = BrowserPopupPolicy.requireUserGesture {
    didSet { applyPopupPolicy() }
  }

  /// Checked for every navigation in `decidePolicyFor navigationAction`, redirects included.
  var urlPolicy: (any BrowserURLPolicy)?

  var platformView: BrowserPlatformView { webView }

  convenience init(profile: BrowserProfile, dataStore: WKWebsiteDataStore) {
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = dataStore
    #if os(iOS)
      configuration.allowsInlineMediaPlayback = true
    #endif
    self.init(profile: profile, configuration: configuration)
  }

  /// `configuration` must be the one WebKit passes for a popup, so the opener link holds.
  /// `makeWebView` lets a test answer what a healthy web view never fails at.
  init(
    profile: BrowserProfile, configuration: WKWebViewConfiguration,
    makeWebView: (WKWebViewConfiguration) -> WKWebView = {
      WKWebView(frame: .zero, configuration: $0)
    }
  ) {
    self.profile = profile
    SystemPageBridge.shared.install(in: configuration.userContentController)
    webView = makeWebView(configuration)
    super.init()
    applyPopupPolicy()
    webView.navigationDelegate = self
    webView.uiDelegate = self
    webView.isInspectable = true
    #if os(iOS)
      webView.isFindInteractionEnabled = true
    #endif
    SystemPageBridge.shared.register(self)
    observeWebView()
  }

  private func observeWebView() {
    observations = [
      webView.observe(\.url, options: [.initial, .new]) { [weak self] _, _ in
        MainActor.assumeIsolated { self?.syncState() }
      },
      webView.observe(\.title, options: [.new]) { [weak self] _, _ in
        MainActor.assumeIsolated { self?.syncState() }
      },
      webView.observe(\.isLoading, options: [.new]) { [weak self] _, _ in
        MainActor.assumeIsolated { self?.syncState() }
      },
      webView.observe(\.estimatedProgress, options: [.new]) { [weak self] _, _ in
        MainActor.assumeIsolated { self?.syncState() }
      },
      webView.observe(\.canGoBack, options: [.new]) { [weak self] _, _ in
        MainActor.assumeIsolated { self?.syncState() }
      },
      webView.observe(\.canGoForward, options: [.new]) { [weak self] _, _ in
        MainActor.assumeIsolated { self?.syncState() }
      },
      webView.observe(\.pageZoom, options: [.new]) { [weak self] _, _ in
        MainActor.assumeIsolated { self?.syncState() }
      },
    ]
  }

  private func syncState() {
    state.url = webView.url
    state.title = webView.title ?? ""
    state.isLoading = webView.isLoading
    state.estimatedProgress = webView.estimatedProgress
    state.canGoBack = webView.canGoBack
    state.canGoForward = webView.canGoForward
    state.zoomFactor = webView.pageZoom
  }

  func load(_ url: URL) {
    guard !state.isClosed else { return }
    if let urlPolicy, case .deny(let reason) = urlPolicy.evaluate(url) {
      state.lastError = .navigationBlocked(url: url, reason: reason)
      return
    }
    state.lastError = nil
    if url.isFileURL {
      webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
    } else {
      webView.load(URLRequest(url: url))
    }
  }

  func goBack() {
    guard !state.isClosed else { return }
    webView.goBack()
  }

  func goForward() {
    guard !state.isClosed else { return }
    webView.goForward()
  }

  func reload() {
    guard !state.isClosed else { return }
    webView.reload()
  }

  func stopLoading() {
    guard !state.isClosed else { return }
    webView.stopLoading()
  }

  func evaluateJavaScript(_ script: String) async throws(BrowserError) -> BrowserScriptValue {
    guard !state.isClosed else { throw .tabClosed }
    typealias Outcome = Result<BrowserScriptValue, BrowserError>
    let result: Outcome = await withCheckedContinuation { continuation in
      webView.evaluateJavaScript(script) { value, error in
        if let error {
          continuation.resume(returning: .failure(Self.scriptError(error)))
          return
        }
        continuation.resume(
          returning: Result { () throws(BrowserError) in
            try BrowserScriptValue(foundationObject: value)
          })
      }
    }
    return try result.get()
  }

  static func scriptError(_ error: any Error) -> BrowserError {
    let nsError = error as NSError
    if let message = nsError.userInfo["WKJavaScriptExceptionMessage"] as? String {
      return .scriptFailed(message: message)
    }
    return .scriptFailed(message: nsError.localizedDescription)
  }

  func takeSnapshotPNG() async throws(BrowserError) -> Data {
    guard !state.isClosed else { throw .tabClosed }
    let image: BrowserPlatformImage
    do {
      image = try await webView.takeSnapshot(configuration: nil)
    } catch {
      throw .snapshotFailed(error.localizedDescription)
    }
    guard let data = image.browserPNGData() else {
      throw .snapshotFailed("PNG encoding failed.")
    }
    return data
  }

  func find(_ text: String, forward: Bool, caseSensitive: Bool) async throws(BrowserError)
    -> BrowserFindResult
  {
    guard !state.isClosed else { throw .tabClosed }
    let configuration = WKFindConfiguration()
    configuration.backwards = !forward
    configuration.caseSensitive = caseSensitive
    configuration.wraps = true
    let matchFound = await withCheckedContinuation { continuation in
      webView.find(text, configuration: configuration) { result in
        continuation.resume(returning: result.matchFound)
      }
    }
    return BrowserFindResult(matchFound: matchFound, matchCount: nil, activeMatch: nil)
  }

  func showDevTools() throws(BrowserError) {
    throw .featureUnsupported(
      feature: "opening DevTools from the app (use Safari's Develop menu; the view is inspectable)",
      engine: .system)
  }

  func close() {
    guard !state.isClosed else { return }
    state.isClosed = true
    withdrawPrompts(reason: "The tab was closed.")
    observations.removeAll()
    webView.stopLoading()
    webView.navigationDelegate = nil
    webView.uiDelegate = nil
    webView.removeFromSuperview()
  }

  func report(_ error: any Error, url: URL?) {
    let nsError = error as NSError
    if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorCancelled {
      state.lastError = .navigationCancelled(url: url)
      return
    }
    if nsError.domain == WKErrorDomain, nsError.code == Self.frameLoadInterruptedByPolicyChange {
      return  // The tab cancelled it on purpose (download or policy) and reported why.
    }
    state.lastError = .navigationFailed(
      url: url, code: nsError.code, message: nsError.localizedDescription)
  }

  /// WebKitErrorFrameLoadInterruptedByPolicyChange: a navigation the tab turned into a download
  /// or blocked by policy.
  static let frameLoadInterruptedByPolicyChange = 102

  private func applyPopupPolicy() {
    // WebKit's own blocker handles opens without a user gesture; such blocks are not reported
    // because WebKit exposes no callback for them.
    webView.configuration.preferences.javaScriptCanOpenWindowsAutomatically = popupPolicy == .allow
  }
}

#if os(macOS)
  typealias BrowserPlatformImage = NSImage

  extension NSImage {
    fileprivate func browserPNGData() -> Data? {
      guard let cgImage = cgImage(forProposedRect: nil, context: nil, hints: nil) else {
        return nil
      }
      return NSBitmapImageRep(cgImage: cgImage).representation(using: .png, properties: [:])
    }
  }
#else
  typealias BrowserPlatformImage = UIImage

  extension UIImage {
    fileprivate func browserPNGData() -> Data? {
      pngData()
    }
  }
#endif

/// Browsing state on WebKit: favicons and audible state from a content-world bridge script,
/// mute, zoom, hard reload, history and `interactionState` restore, print and source.
extension SystemBrowserTab {
  func reload(ignoringCache: Bool) {
    guard !state.isClosed else { return }
    if ignoringCache {
      webView.reloadFromOrigin()
    } else {
      webView.reload()
    }
  }

  func stopFinding() {
    guard !state.isClosed else { return }
    // WKWebView selects the match; clearing the selection removes the highlight.
    let done: @MainActor (Result<Any, any Error>) -> Void = { [weak self] result in
      if case .failure(let error) = result {
        self?.state.report(.findFailed(error.localizedDescription))
      }
    }
    webView.evaluateJavaScript(
      "window.getSelection()?.removeAllRanges(); true", in: nil, in: .page,
      completionHandler: done)
  }

  func setZoomFactor(_ factor: Double) {
    guard !state.isClosed else { return }
    webView.pageZoom = factor
    state.zoomFactor = factor
  }

  func setAudioMuted(_ muted: Bool) {
    guard !state.isClosed else { return }
    state.isMuted = muted
    for frame in bridgeFrames.values {
      applyMute(in: frame)
    }
  }

  func applyMute(in frame: WKFrameInfo?) {
    let script = "globalThis.__omnigentBrowser?.setMuted(\(state.isMuted)) ?? false"
    let done: @MainActor (Result<Any, any Error>) -> Void = { [weak self] result in
      guard case .failure(let error) = result else { return }
      // A frame that went away since it said hello has nothing left to mute.
      if (error as NSError).code == WKError.Code.javaScriptInvalidFrameTarget.rawValue { return }
      self?.state.report(.scriptFailed(message: "Muting failed: \(error.localizedDescription)"))
    }
    webView.evaluateJavaScript(
      script, in: frame, in: SystemPageBridge.world, completionHandler: done)
  }

  var navigationHistory: BrowserNavigationHistory {
    let list = webView.backForwardList
    var items = list.backList
    if let current = list.currentItem { items.append(current) }
    let index = items.count - 1
    items += list.forwardList
    return BrowserNavigationHistory(
      entries: items.map { BrowserNavigationEntry(url: $0.url, title: $0.title ?? "") },
      currentIndex: max(0, index))
  }

  var engineRestoreData: Data? {
    webView.interactionState as? Data
  }

  func restoreEngineState(_ data: Data) -> Bool {
    guard !state.isClosed else { return false }
    webView.interactionState = data
    return webView.backForwardList.currentItem != nil
  }

  func printPage() throws(BrowserError) {
    guard !state.isClosed else { throw .tabClosed }
    #if os(macOS)
      guard let window = webView.window else {
        throw .printFailed("The page is not in a window.")
      }
      // coverage:off the print sheet; on a Mac the flow testPrintShowsThePrintSheetOnWebKit
      let operation = webView.printOperation(with: NSPrintInfo.shared)
      operation.view?.frame = webView.bounds
      operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
    #else
      let controller = UIPrintInteractionController.shared
      controller.printFormatter = webView.viewPrintFormatter()
      controller.present(animated: true)
    #endif
  }
  // coverage:on

  func viewSourceURL() async throws(BrowserError) -> URL {
    let value = try await evaluateJavaScript("document.documentElement.outerHTML")
    guard let html = value.stringValue else {
      throw .scriptFailed(message: "The page has no source to show.")
    }
    let doctype = "<!DOCTYPE html>\n"
    let encoded = Data((doctype + html).utf8).base64EncodedString()
    let address = "data:text/plain;charset=utf-8;base64,\(encoded)"
    guard let url = URL(string: address) else { throw .invalidURL("view-source") }
    return url
  }

  /// A message from the bridge script in one frame.
  func bridgeMessage(_ body: [String: Any], frame: WKFrameInfo) {
    guard let type = body["type"] as? String, let frameID = body["frame"] as? String else {
      Logger.systemEngine.error("Bridge message without a type or frame.")
      return
    }
    switch type {
    case "ready":
      bridgeFrames[frameID] = frame
      if state.isMuted { applyMute(in: frame) }
    case "audio":
      audibleFrames[frameID] = body["audible"] as? Bool ?? false
      state.isAudible = audibleFrames.values.contains(true)
    case "gone":
      bridgeFrames[frameID] = nil
      audibleFrames[frameID] = nil
      state.isAudible = audibleFrames.values.contains(true)
    case "favicon":
      guard frame.isMainFrame else { return }
      state.faviconURL = (body["url"] as? String).flatMap(URL.init(string:))
    default:
      Logger.systemEngine.error("Unknown bridge message \(type, privacy: .public).")
    }
  }

  /// A new main-frame document: frames and their state start over.
  func mainFrameCommitted() {
    bridgeFrames.removeAll()
    audibleFrames.removeAll()
    state.isAudible = false
    state.faviconURL = nil
  }

  /// The world isolated scripts run in, apart from the page's scripts and from the browser's
  /// bridge.
  static let isolatedWorld = WKContentWorld.world(name: "omnigent-design-tools")

  var evaluatesInIsolatedWorld: Bool { true }

  func evaluateIsolatedJavaScript(_ script: String) async throws(BrowserError)
    -> BrowserScriptValue
  {
    guard !state.isClosed else { throw .tabClosed }
    typealias Outcome = Result<BrowserScriptValue, BrowserError>
    let result: Outcome = await withCheckedContinuation { continuation in
      webView.evaluateJavaScript(script, in: nil, in: Self.isolatedWorld) { outcome in
        switch outcome {
        case .success(let value):
          continuation.resume(
            returning: Result { () throws(BrowserError) in
              try BrowserScriptValue(foundationObject: value)
            })
        case .failure(let error):
          continuation.resume(returning: .failure(Self.scriptError(error)))
        }
      }
    }
    return try result.get()
  }
}

/// Routes bridge messages to the tab whose web view sent them. One instance serves every
/// content controller, which keeps it alive; tabs are held weakly.
final class SystemPageBridge: NSObject, WKScriptMessageHandler {
  static let shared = SystemPageBridge()
  static let world = WKContentWorld.world(name: "omnigent-browser")
  static let handlerName = "omnigentBrowser"

  private let tabs = NSMapTable<WKWebView, SystemBrowserTab>.weakToWeakObjects()
  private let installed = NSHashTable<WKUserContentController>.weakObjects()

  /// Adds the script and handler to `controller` once. Popups share their opener's controller.
  func install(in controller: WKUserContentController) {
    guard !installed.contains(controller) else { return }
    installed.add(controller)
    controller.addUserScript(
      WKUserScript(
        source: Self.source, injectionTime: .atDocumentStart, forMainFrameOnly: false,
        in: Self.world))
    controller.add(self, contentWorld: Self.world, name: Self.handlerName)
  }

  func register(_ tab: SystemBrowserTab) {
    tabs.setObject(tab, forKey: tab.webView)
  }

  func userContentController(
    _ userContentController: WKUserContentController, didReceive message: WKScriptMessage
  ) {
    guard let webView = message.webView, let tab = tabs.object(forKey: webView) else { return }
    guard let body = message.body as? [String: Any] else {
      Logger.systemEngine.error("Bridge message body is not an object.")
      return
    }
    tab.bridgeMessage(body, frame: message.frameInfo)
  }

  /// Reports the page icon (main frame) and whether media plays with sound, and mutes media on
  /// request. Media the browser muted counts as audible, so the tab still shows a muted speaker.
  static let source = """
    (() => {
      if (globalThis.__omnigentBrowser) return;
      const frame = crypto.randomUUID();
      const post = (message) =>
        window.webkit.messageHandlers.\(handlerName).postMessage({ ...message, frame });
      let muted = false;
      const mutedByBrowser = new WeakSet();
      const seen = new WeakSet();
      let tracked = [];
      let lastAudible = null;
      const media = () => {
        tracked = tracked.filter((ref) => ref.deref() !== undefined);
        const all = new Set(document.querySelectorAll('audio, video'));
        for (const ref of tracked) all.add(ref.deref());
        return [...all].filter(Boolean);
      };
      const applyMute = (element) => {
        if (muted && !element.muted) { mutedByBrowser.add(element); element.muted = true; }
        if (!muted && mutedByBrowser.has(element)) { mutedByBrowser.delete(element); element.muted = false; }
      };
      const audible = (element) => !element.paused && !element.ended && element.volume > 0 &&
        element.readyState >= 2 && (!element.muted || mutedByBrowser.has(element));
      const reportAudio = () => {
        const now = media().some(audible);
        if (now !== lastAudible) { lastAudible = now; post({ type: 'audio', audible: now }); }
      };
      for (const type of ['play', 'playing', 'pause', 'ended', 'volumechange', 'emptied',
        'loadeddata']) {
        document.addEventListener(type, (event) => {
          const target = event.target;
          if (target instanceof HTMLMediaElement) {
            if (!seen.has(target)) { seen.add(target); tracked.push(new WeakRef(target)); }
            applyMute(target);
          }
          reportAudio();
        }, true);
      }
      let lastIcon = null;
      const reportIcon = () => {
        if (window !== window.top || !/^https?:$/.test(location.protocol)) return;
        const links = [...document.querySelectorAll('link[rel][href]')].filter((link) =>
          /(^|\\s)(icon|apple-touch-icon)(\\s|$)/i.test(link.rel));
        const score = (link) => {
          const size = parseInt((link.sizes?.value || '').split('x')[0], 10) || 16;
          const touch = /apple-touch-icon/i.test(link.rel) ? 1000 : 0;
          return touch + Math.abs(size - 32);
        };
        links.sort((a, b) => score(a) - score(b));
        const href = links[0]?.href || new URL('/favicon.ico', location.href).href;
        if (href !== lastIcon) { lastIcon = href; post({ type: 'favicon', url: href }); }
      };
      globalThis.__omnigentBrowser = {
        setMuted(value) { muted = value; media().forEach(applyMute); reportAudio(); return true; },
      };
      post({ type: 'ready' });
      addEventListener('pagehide', () => post({ type: 'gone' }));
      const watchHead = () => {
        reportIcon();
        new MutationObserver(reportIcon).observe(document.head || document.documentElement,
          { childList: true, subtree: true, attributes: true, attributeFilter: ['href', 'rel'] });
      };
      if (document.readyState === 'loading') {
        document.addEventListener('DOMContentLoaded', watchHead, { once: true });
      } else {
        watchHead();
      }
    })();
    """
}

extension Logger {
  static let systemEngine = Logger(subsystem: "ai.omnigent.browser", category: "webkit")
}

/// Profile data on WebKit: one `WKWebsiteDataStore` per persistent profile.
extension SystemBrowserEngine {
  /// See `BrowserEngine.removeData(_:for:since:origins:)`. WebKit clears every site.
  public func removeData(
    _ types: BrowserDataTypes, for profile: BrowserProfile, since: Date?, origins: [URL]
  ) async throws(BrowserError) {
    var kinds: Set<String> = []
    let all = WKWebsiteDataStore.allWebsiteDataTypes()
    if types.contains(.cookies) { kinds.insert(WKWebsiteDataTypeCookies) }
    let caches: Set<String> = [
      WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache, WKWebsiteDataTypeFetchCache,
    ]
    if types.contains(.cache) { kinds.formUnion(caches) }
    if types.contains(.siteData) {
      kinds.formUnion(all.subtracting(caches).subtracting([WKWebsiteDataTypeCookies]))
    }
    guard !kinds.isEmpty else { return }
    await dataStore(for: profile).removeData(ofTypes: kinds, modifiedSince: since ?? .distantPast)
  }

  /// See `BrowserEngine.deleteProfileData(_:)`.
  public func deleteProfileData(_ profile: BrowserProfile) async throws(BrowserError) {
    try await removeData(.engineData, for: profile, since: nil, origins: [])
    switch profile.persistence {
    case .ephemeral:
      forgetEphemeralStore(profile)
    case .persistent:
      await Self.removeStore(profile.dataStoreIdentifier)
    }
  }

  /// The network process lets go of a store shortly after its last web view; the data is already
  /// cleared, so a store still in use is removed at the next launch instead.
  static func removeStore(
    _ identifier: UUID, remove: StoreRemoval = WKWebsiteDataStore.remove(forIdentifier:),
    retryDelay: Duration = .milliseconds(300), defaults: UserDefaults = .standard
  ) async {
    for attempt in 0..<5 {
      do {
        try await remove(identifier)
        return
      } catch {
        Logger.systemEngine.info(
          "Data store busy (\(attempt)): \(error.localizedDescription, privacy: .public)")
      }
      do {
        try await Task.sleep(for: retryDelay * (attempt + 1))
      } catch {
        break
      }
    }
    queueStoreRemoval(identifier, defaults: defaults)
  }

  /// Removes a persistent profile's WebKit data store, or says why it couldn't.
  typealias StoreRemoval = @MainActor (UUID) async throws -> Void

  static let pendingRemovalKey = "ai.omnigent.browser.webkit.pendingStoreRemovals"

  static func queueStoreRemoval(_ identifier: UUID, defaults: UserDefaults = .standard) {
    var pending = defaults.stringArray(forKey: pendingRemovalKey) ?? []
    if !pending.contains(identifier.uuidString) { pending.append(identifier.uuidString) }
    defaults.set(pending, forKey: pendingRemovalKey)
  }

  /// Removes data stores of profiles deleted while their store was in use. Called before any
  /// tab exists.
  static func removeQueuedStores(
    remove: StoreRemoval = WKWebsiteDataStore.remove(forIdentifier:),
    defaults: UserDefaults = .standard
  ) async {
    let pending = defaults.stringArray(forKey: pendingRemovalKey) ?? []
    guard !pending.isEmpty else { return }
    var remaining: [String] = []
    for raw in pending {
      guard let identifier = UUID(uuidString: raw) else { continue }
      do {
        try await remove(identifier)
      } catch {
        Logger.systemEngine.error(
          "Removing the deleted profile's store \(raw, privacy: .public) failed: \(error.localizedDescription, privacy: .public)"
        )
        remaining.append(raw)
      }
    }
    defaults.set(remaining, forKey: pendingRemovalKey)
  }
}
