public import Foundation
internal import WebKit
internal import os
#if os(macOS)
  internal import AppKit
#else
  internal import UIKit
#endif
/// The OS-provided web engine, currently WKWebView.
public final class SystemBrowserEngine: BrowserEngine {
  /// Always `.system`.
  public let kind = BrowserEngineKind.system
  private var ephemeralStores: [String: WKWebsiteDataStore] = [:]
  typealias StoreRemoval = @MainActor (UUID) async throws -> Void
  static let pendingRemovalKey = "ai.omnigent.browser.webkit.pendingStoreRemovals"
  /// Creates the engine, removing data stores of profiles deleted while they were in use.
  public init() { Task { await Self.removeQueuedStores() } }
  /// Creates a WebKit tab in `profile` and optionally loads `initialURL`.
  public func makeTab(profile: BrowserProfile, initialURL: URL?) throws(BrowserError) -> any BrowserTab {
    let tab = SystemBrowserTab(profile: profile, dataStore: dataStore(for: profile))
    if let initialURL { tab.load(initialURL) }
    return tab
  }
  func forgetEphemeralStore(_ profile: BrowserProfile) { ephemeralStores[profile.identifier] = nil }
  func dataStore(for profile: BrowserProfile) -> WKWebsiteDataStore {
    if profile.persistence == .persistent { return WKWebsiteDataStore(forIdentifier: profile.dataStoreIdentifier) }
    if let store = ephemeralStores[profile.identifier] { return store }
    let store = WKWebsiteDataStore.nonPersistent()
    ephemeralStores[profile.identifier] = store
    return store
  }
  /// Removes WebKit website data for `profile` (WebKit clears all origins).
  public func removeData(_ types: BrowserDataTypes, for profile: BrowserProfile, since: Date?, origins: [URL]) async throws(BrowserError) {
    var kinds: Set<String> = []
    let caches: Set<String> = [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache, WKWebsiteDataTypeFetchCache]
    if types.contains(.cookies) { kinds.insert(WKWebsiteDataTypeCookies) }
    if types.contains(.cache) { kinds.formUnion(caches) }
    if types.contains(.siteData) { kinds.formUnion(WKWebsiteDataStore.allWebsiteDataTypes().subtracting(caches).subtracting([WKWebsiteDataTypeCookies])) }
    if !kinds.isEmpty { await dataStore(for: profile).removeData(ofTypes: kinds, modifiedSince: since ?? .distantPast) }
  }
  /// Removes all WebKit data for `profile` and deletes its persistent store if any.
  public func deleteProfileData(_ profile: BrowserProfile) async throws(BrowserError) {
    try await removeData(.engineData, for: profile, since: nil, origins: [])
    if profile.persistence == .ephemeral { forgetEphemeralStore(profile) } else { await Self.removeStore(profile.dataStoreIdentifier) }
  }
  static func removeStore(_ identifier: UUID, remove: StoreRemoval = WKWebsiteDataStore.remove(forIdentifier:), retryDelay: Duration = .milliseconds(300), defaults: UserDefaults = .standard) async {
    for attempt in 0..<5 {
      do {
        try await remove(identifier)
        return
      } catch { Logger.systemEngine.info("Data store busy (\(attempt)): \(error.localizedDescription, privacy: .public)") }
      do { try await Task.sleep(for: retryDelay * (attempt + 1)) } catch { break }
    }
    queueStoreRemoval(identifier, defaults: defaults)
  }
  static func queueStoreRemoval(_ identifier: UUID, defaults: UserDefaults = .standard) {
    var pending = defaults.stringArray(forKey: pendingRemovalKey) ?? []
    if !pending.contains(identifier.uuidString) { pending.append(identifier.uuidString) }
    defaults.set(pending, forKey: pendingRemovalKey)
  }
  static func removeQueuedStores(remove: StoreRemoval = WKWebsiteDataStore.remove(forIdentifier:), defaults: UserDefaults = .standard) async {
    let pending = defaults.stringArray(forKey: pendingRemovalKey) ?? []
    guard !pending.isEmpty else { return }
    var remaining: [String] = []
    for raw in pending {
      guard let identifier = UUID(uuidString: raw) else { continue }
      do { try await remove(identifier) } catch {
        Logger.systemEngine.error("Removing the deleted profile's store \(raw, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
        remaining.append(raw)
      }
    }
    defaults.set(remaining, forKey: pendingRemovalKey)
  }
}
final class SystemBrowserTab: NSObject, BrowserTab {
  let engineKind = BrowserEngineKind.system, profile: BrowserProfile, state = BrowserTabState(), webView: WKWebView
  private var observations: [NSKeyValueObservation] = []
  weak var delegate: (any BrowserTabDelegate)?
  var certificateExceptions: Set<String> = [], downloadTrackers: [ObjectIdentifier: SystemDownloadTracker] = [:], bridgeFrames: [String: WKFrameInfo] = [:], audibleFrames: [String: Bool] = [:], urlPolicy: (any BrowserURLPolicy)?
  private(set) lazy var agentInput: any BrowserAgentInput = SystemAgentInput(tab: self)
  var popupPolicy = BrowserPopupPolicy.requireUserGesture { didSet { applyPopupPolicy() } }
  var platformView: BrowserPlatformView { webView }
  static let frameLoadInterruptedByPolicyChange = 102, isolatedWorld = WKContentWorld.world(name: "omnigent-design-tools")
  var evaluatesInIsolatedWorld: Bool { true }
  convenience init(profile: BrowserProfile, dataStore: WKWebsiteDataStore) {
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = dataStore
    #if !os(macOS)
      configuration.allowsInlineMediaPlayback = true
    #endif
    self.init(profile: profile, configuration: configuration)
  }
  init(profile: BrowserProfile, configuration: WKWebViewConfiguration, makeWebView: (WKWebViewConfiguration) -> WKWebView = { WKWebView(frame: .zero, configuration: $0) }) {
    self.profile = profile
    SystemPageBridge.shared.install(in: configuration.userContentController)
    webView = makeWebView(configuration)
    super.init()
    applyPopupPolicy()
    (webView.navigationDelegate, webView.uiDelegate, webView.isInspectable) = (self, self, true)
    #if !os(macOS)
      webView.isFindInteractionEnabled = true
    #endif
    SystemPageBridge.shared.register(self)
    observeWebView()
  }
  isolated deinit {
    for prompt in state.pendingPrompts {
      prompt.cancelOrDeny()
      prompt.base.withdraw(reason: "The tab was closed.")
      state.remove(prompt.base)
    }
    observations.removeAll()
    (webView.navigationDelegate, webView.uiDelegate) = (nil, nil)
  }
  private func observeWebView() {
    func watch<Value>(_ keyPath: KeyPath<WKWebView, Value>, options: NSKeyValueObservingOptions = [.new]) -> NSKeyValueObservation {
      webView.observe(keyPath, options: options) { [weak self] _, _ in MainActor.assumeIsolated { self?.syncState() } }
    }
    observations = [watch(\.url, options: [.initial, .new]), watch(\.title), watch(\.isLoading), watch(\.estimatedProgress), watch(\.canGoBack), watch(\.canGoForward), watch(\.pageZoom)]
  }
  private func syncState() {
    (state.url, state.title, state.isLoading, state.estimatedProgress, state.canGoBack, state.canGoForward, state.zoomFactor) = (
      webView.url, webView.title ?? "", webView.isLoading, webView.estimatedProgress, webView.canGoBack, webView.canGoForward, webView.pageZoom)
  }
  func load(_ url: URL) {
    guard !state.isClosed else { return }
    if let urlPolicy, case .deny(let reason) = urlPolicy.evaluate(url) {
      state.lastError = .navigationBlocked(url: url, reason: reason)
      return
    }
    state.lastError = nil
    if url.isFileURL { webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent()) } else { webView.load(URLRequest(url: url)) }
  }
  func goBack() { if !state.isClosed { webView.goBack() } }
  func goForward() { if !state.isClosed { webView.goForward() } }
  func reload() { if !state.isClosed { webView.reload() } }
  func reload(ignoringCache: Bool) { if !state.isClosed { if ignoringCache { webView.reloadFromOrigin() } else { webView.reload() } } }
  func stopLoading() { if !state.isClosed { webView.stopLoading() } }
  private static func scriptOutcome(_ value: Any?, error: (any Error)? = nil) -> Result<BrowserScriptValue, BrowserError> { error.map { .failure(scriptError($0)) } ?? Result { () throws(BrowserError) in try BrowserScriptValue(foundationObject: value) } }
  func evaluateJavaScript(_ script: String) async throws(BrowserError) -> BrowserScriptValue {
    guard !state.isClosed else { throw .tabClosed }
    let result: Result<BrowserScriptValue, BrowserError> = await withCheckedContinuation { continuation in webView.evaluateJavaScript(script) { continuation.resume(returning: Self.scriptOutcome($0, error: $1)) } }
    return try result.get()
  }
  func evaluateIsolatedJavaScript(_ script: String) async throws(BrowserError) -> BrowserScriptValue {
    guard !state.isClosed else { throw .tabClosed }
    let result: Result<BrowserScriptValue, BrowserError> = await withCheckedContinuation { continuation in webView.evaluateJavaScript(script, in: nil, in: Self.isolatedWorld) { continuation.resume(returning: $0.mapError(Self.scriptError).flatMap { Self.scriptOutcome($0) }) } }
    return try result.get()
  }
  static func scriptError(_ error: any Error) -> BrowserError {
    let nsError = error as NSError
    return .scriptFailed(message: nsError.userInfo["WKJavaScriptExceptionMessage"] as? String ?? nsError.localizedDescription)
  }
  func takeSnapshotPNG() async throws(BrowserError) -> Data {
    guard !state.isClosed else { throw .tabClosed }
    let image: BrowserPlatformImage
    do { image = try await webView.takeSnapshot(configuration: nil) } catch { throw .snapshotFailed(error.localizedDescription) }
    guard let data = image.browserPNGData() else { throw .snapshotFailed("PNG encoding failed.") }
    return data
  }
  func find(_ text: String, forward: Bool, caseSensitive: Bool) async throws(BrowserError) -> BrowserFindResult {
    guard !state.isClosed else { throw .tabClosed }
    let configuration = WKFindConfiguration()
    (configuration.backwards, configuration.caseSensitive, configuration.wraps) = (!forward, caseSensitive, true)
    let matchFound = await withCheckedContinuation { continuation in webView.find(text, configuration: configuration) { continuation.resume(returning: $0.matchFound) } }
    return BrowserFindResult(matchFound: matchFound, matchCount: nil, activeMatch: nil)
  }
  func stopFinding() {
    guard !state.isClosed else { return }
    webView.evaluateJavaScript("window.getSelection()?.removeAllRanges(); true", in: nil, in: .page) { [weak self] in if case .failure(let error) = $0 { self?.state.report(.findFailed(error.localizedDescription)) } }
  }
  func showDevTools() throws(BrowserError) { throw .featureUnsupported(feature: "opening DevTools from the app (use Safari's Develop menu; the view is inspectable)", engine: .system) }
  func setZoomFactor(_ factor: Double) { if !state.isClosed { (webView.pageZoom, state.zoomFactor) = (factor, factor) } }
  func setAudioMuted(_ muted: Bool) {
    guard !state.isClosed else { return }
    state.isMuted = muted
    bridgeFrames.values.forEach(applyMute(in:))
  }
  func applyMute(in frame: WKFrameInfo?) {
    webView.evaluateJavaScript("globalThis.__omnigentBrowser?.setMuted(\(state.isMuted)) ?? false", in: frame, in: SystemPageBridge.world) { [weak self] result in
      guard case .failure(let error) = result, (error as NSError).code != WKError.Code.javaScriptInvalidFrameTarget.rawValue else { return }
      self?.state.report(.scriptFailed(message: "Muting failed: \(error.localizedDescription)"))
    }
  }
  var navigationHistory: BrowserNavigationHistory {
    let list = webView.backForwardList
    let leading = list.backList + (list.currentItem.map { [$0] } ?? [])
    return BrowserNavigationHistory(entries: (leading + list.forwardList).map { BrowserNavigationEntry(url: $0.url, title: $0.title ?? "") }, currentIndex: max(0, leading.count - 1))
  }
  var engineRestoreData: Data? { webView.interactionState as? Data }
  func restoreEngineState(_ data: Data) -> Bool {
    guard !state.isClosed else { return false }
    webView.interactionState = data
    return webView.backForwardList.currentItem != nil
  }
  func printPage() throws(BrowserError) {
    guard !state.isClosed else { throw .tabClosed }
    #if os(macOS)
      guard let window = webView.window else { throw .printFailed("The page is not in a window.") }
      // coverage:off the print sheet; on a Mac the flow testPrintShowsThePrintSheetOnWebKit
      let operation = webView.printOperation(with: NSPrintInfo.shared)
      operation.view?.frame = webView.bounds
      operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
      // coverage:on
    #else
      // coverage:off
      guard webView.window != nil else { throw .printFailed("The page is not in a window.") }
      let controller = UIPrintInteractionController.shared
      controller.printFormatter = webView.viewPrintFormatter()
      let presented: Bool
      if UIDevice.current.userInterfaceIdiom == .pad || webView.traitCollection.horizontalSizeClass == .regular {
        let anchor = CGRect(x: webView.bounds.midX, y: webView.bounds.minY + 44, width: 1, height: 1)
        presented = controller.present(from: anchor, in: webView, animated: true)
      } else {
        presented = controller.present(animated: true)
      }
      guard presented else { throw .printFailed("The print sheet could not be presented.") }
      // coverage:on
    #endif
  }
  func viewSourceURL() async throws(BrowserError) -> URL {
    guard let html = (try await evaluateJavaScript("document.documentElement.outerHTML")).stringValue else { throw .scriptFailed(message: "The page has no source to show.") }
    guard let url = URL(string: "data:text/plain;charset=utf-8;base64,\(Data(("<!DOCTYPE html>\n" + html).utf8).base64EncodedString())") else { throw .invalidURL("view-source") }
    return url
  }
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
      (bridgeFrames[frameID], audibleFrames[frameID]) = (nil, nil)
      state.isAudible = audibleFrames.values.contains(true)
    case "favicon": if frame.isMainFrame { state.faviconURL = (body["url"] as? String).flatMap(URL.init(string:)) }
    default: Logger.systemEngine.error("Unknown bridge message \(type, privacy: .public).")
    }
  }
  func mainFrameCommitted() {
    bridgeFrames.removeAll()
    audibleFrames.removeAll()
    (state.isAudible, state.faviconURL) = (false, nil)
  }
  func close() {
    guard !state.isClosed else { return }
    state.isClosed = true
    withdrawPrompts(reason: "The tab was closed.")
    observations.removeAll()
    webView.stopLoading()
    (webView.navigationDelegate, webView.uiDelegate) = (nil, nil)
    webView.removeFromSuperview()
  }
  func report(_ error: any Error, url: URL?) {
    let nsError = error as NSError
    if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorCancelled { state.lastError = .navigationCancelled(url: url) }
    else if nsError.domain == WKErrorDomain, nsError.code == Self.frameLoadInterruptedByPolicyChange { return }
    else { state.lastError = .navigationFailed(url: url, code: nsError.code, message: nsError.localizedDescription) }
  }
  private func applyPopupPolicy() { webView.configuration.preferences.javaScriptCanOpenWindowsAutomatically = popupPolicy == .allow }
}
final class SystemPageBridge: NSObject, WKScriptMessageHandler {
  static let shared = SystemPageBridge(), world = WKContentWorld.world(name: "omnigent-browser"), handlerName = "omnigentBrowser"
  private let tabs = NSMapTable<WKWebView, SystemBrowserTab>.weakToWeakObjects(), installed = NSHashTable<WKUserContentController>.weakObjects()
  func install(in controller: WKUserContentController) {
    guard !installed.contains(controller) else { return }
    installed.add(controller)
    controller.addUserScript(WKUserScript(source: Self.source, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: Self.world))
    controller.add(self, contentWorld: Self.world, name: Self.handlerName)
  }
  func register(_ tab: SystemBrowserTab) { tabs.setObject(tab, forKey: tab.webView) }
  func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
    guard let webView = message.webView, let tab = tabs.object(forKey: webView) else { return }
    if let body = message.body as? [String: Any] { tab.bridgeMessage(body, frame: message.frameInfo) } else { Logger.systemEngine.error("Bridge message body is not an object.") }
  }
  static let source = "(() => { if (globalThis.__omnigentBrowser) return; const frame = crypto.randomUUID(), post = (m) => window.webkit.messageHandlers.\(handlerName).postMessage({ ...m, frame }), mutedByBrowser = new WeakSet(), seen = new WeakSet(); let muted = false, tracked = [], lastAudible = null, lastIcon = null; const media = () => { tracked = tracked.filter((r) => r.deref() !== undefined); const all = new Set(document.querySelectorAll('audio, video')); for (const r of tracked) all.add(r.deref()); return [...all].filter(Boolean); }; const applyMute = (e) => { if (muted && !e.muted) { mutedByBrowser.add(e); e.muted = true; } if (!muted && mutedByBrowser.has(e)) { mutedByBrowser.delete(e); e.muted = false; } }; const audible = (e) => !e.paused && !e.ended && e.volume > 0 && e.readyState >= 2 && (!e.muted || mutedByBrowser.has(e)); const reportAudio = () => { const now = media().some(audible); if (now !== lastAudible) { lastAudible = now; post({ type: 'audio', audible: now }); } }; for (const type of ['play','playing','pause','ended','volumechange','emptied','loadeddata']) document.addEventListener(type, (ev) => { const t = ev.target; if (t instanceof HTMLMediaElement) { if (!seen.has(t)) { seen.add(t); tracked.push(new WeakRef(t)); } applyMute(t); } reportAudio(); }, true); const reportIcon = () => { if (window !== window.top || !/^https?:$/.test(location.protocol)) return; const links = [...document.querySelectorAll('link[rel][href]')].filter((l) => /(^|\\s)(icon|apple-touch-icon)(\\s|$)/i.test(l.rel)); const score = (l) => (/apple-touch-icon/i.test(l.rel) ? 1000 : 0) + Math.abs((parseInt((l.sizes?.value || '').split('x')[0], 10) || 16) - 32); links.sort((a, b) => score(a) - score(b)); const href = links[0]?.href || new URL('/favicon.ico', location.href).href; if (href !== lastIcon) { lastIcon = href; post({ type: 'favicon', url: href }); } }; globalThis.__omnigentBrowser = { setMuted(v) { muted = v; media().forEach(applyMute); reportAudio(); return true; } }; post({ type: 'ready' }); addEventListener('pagehide', () => post({ type: 'gone' })); const watchHead = () => { reportIcon(); new MutationObserver(reportIcon).observe(document.head || document.documentElement, { childList: true, subtree: true, attributes: true, attributeFilter: ['href', 'rel'] }); }; if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', watchHead, { once: true }); else watchHead(); })();"
}
extension Logger { static let systemEngine = Logger.browser("webkit") }
#if os(macOS)
  typealias BrowserPlatformImage = NSImage
  extension NSImage { fileprivate func browserPNGData() -> Data? { cgImage(forProposedRect: nil, context: nil, hints: nil).flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) } } }
#else
  typealias BrowserPlatformImage = UIImage
  extension UIImage { fileprivate func browserPNGData() -> Data? { pngData() } }
#endif
