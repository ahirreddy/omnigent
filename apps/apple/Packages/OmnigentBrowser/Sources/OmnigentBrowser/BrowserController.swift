public import Foundation
public import Observation
public import OmnigentPlatform
#if os(macOS)
  internal import AppKit
#else
  internal import UIKit
#endif
/// Owns the tab for one browser surface and handles engine selection and failure.
@Observable public final class BrowserController {
  /// What the browser surface should display.
  public enum Content {
    case idle
    case tab(any BrowserTab)
    case engineUnavailable(requested: BrowserEngineKind, error: BrowserError)
  }
  /// Engine preference shared with settings.
  public let preferences: BrowserPreferences
  /// Storage profile for every tab this controller creates.
  public let profile: BrowserProfile
  @ObservationIgnored private let provider: any BrowserEngineProvider
  /// Answers the prompts, popups and downloads of this controller's tabs.
  public let presenter: BrowserPromptPresenter
  /// Engine pinned for this surface (e.g. Chromium for agent DevTools), or `nil`.
  public private(set) var pinnedEngine: BrowserEngineKind?
  /// Current content.
  public private(set) var content: Content = .idle
  /// The URL to restore when a tab is (re)created.
  public private(set) var requestedURL: URL?
  /// Initializes a newly created tab (e.g. restoring history across engine switches).
  @ObservationIgnored public var prepareTab: ((any BrowserTab) -> Void)?
  /// Called with the tab an engine switch or retry is about to close.
  @ObservationIgnored public var willReplaceTab: ((any BrowserTab) -> Void)?
  /// Creates a controller. Call `activate()` to create the first tab.
  public init(profile: BrowserProfile, preferences: BrowserPreferences, provider: any BrowserEngineProvider, initialURL: URL?, presenter: BrowserPromptPresenter = .shared, pinnedEngine: BrowserEngineKind? = nil) {
    (self.profile, self.preferences, self.provider, self.presenter, self.pinnedEngine, requestedURL) = (profile, preferences, provider, presenter, pinnedEngine, initialURL)
  }
  /// Wraps a tab that already exists, such as a popup a page opened.
  public init(adopting tab: any BrowserTab, preferences: BrowserPreferences, provider: any BrowserEngineProvider, presenter: BrowserPromptPresenter = .shared) {
    (profile, self.preferences, self.provider, self.presenter, requestedURL, tab.delegate, content) = (tab.profile, preferences, provider, presenter, tab.state.url, presenter, .tab(tab))
  }
  /// Opens a popup the policy blocked, in a new tab without an opener.
  public func openBlockedPopup(_ popup: BrowserBlockedPopup) {
    guard let opener = tab, let url = popup.url else { return }
    opener.state.dismissBlockedPopup()
    do {
      let newTab = try provider.engine(for: opener.engineKind).makeTab(profile: profile, initialURL: url)
      newTab.popupPolicy = opener.popupPolicy
      presenter.tab(opener, didOpen: BrowserPopup(tab: newTab, opener: opener, targetURL: url, disposition: .foregroundTab, requestedSize: nil))
    } catch { opener.state.report(error) }
  }
  /// The live tab, if any.
  public var tab: (any BrowserTab)? { if case .tab(let tab) = content { tab } else { nil } }
  /// The engine of the live tab, or the one that failed.
  public var activeEngine: BrowserEngineKind? {
    switch content {
    case .idle: nil
    case .tab(let tab): tab.engineKind
    case .engineUnavailable(let requested, _): requested
    }
  }
  /// Availability of an engine, for pickers and settings.
  public func availability(of kind: BrowserEngineKind) -> BrowserEngineAvailability { provider.availability(of: kind) }
  /// Engines this build offers, in display order.
  public var offeredEngines: [BrowserEngineKind] { provider.offeredEngines }
  /// The engine new tabs use: the pinned one, else the preference.
  public var wantedEngine: BrowserEngineKind { pinnedEngine ?? preferences.engine }
  /// Creates a tab for the wanted engine if none matches it yet.
  public func activate() {
    let wanted = wantedEngine
    if activeEngine == wanted, case .tab = content { return }
    replaceTab(with: wanted)
  }
  /// Persists `kind` as the preferred engine, unpins, and rebuilds the tab at the current URL.
  public func switchEngine(to kind: BrowserEngineKind) {
    (preferences.engine, pinnedEngine) = (kind, nil)
    replaceTab(with: kind)
  }
  /// Retries the wanted engine after a failure.
  public func retry() { replaceTab(with: wantedEngine) }
  /// Loads `url` in the live tab, or remembers it for the next tab.
  public func load(_ url: URL) {
    requestedURL = url
    tab?.load(url)
  }
  /// Parses user input from an address field and loads it.
  public func load(addressText: String) throws(BrowserError) { load(try Self.url(fromAddressText: addressText)) }
  /// Closes the live tab.
  public func close() {
    tab?.close()
    content = .idle
  }
  /// Turns address-bar text into a URL, adding `https://` when no scheme is given.
  public nonisolated static func url(fromAddressText text: String) throws(BrowserError) -> URL {
    let trimmed = text.trimmed
    guard !trimmed.isEmpty, !trimmed.contains(" ") else { throw .invalidURL(text) }
    let candidate = trimmed.contains("://") || trimmed.hasPrefix("about:") || trimmed.hasPrefix("data:") ? trimmed : "https://\(trimmed)"
    guard let url = URL(string: candidate), url.scheme != nil else { throw .invalidURL(text) }
    return url
  }
  private func replaceTab(with kind: BrowserEngineKind) {
    if let current = tab {
      willReplaceTab?(current)
      if let url = current.state.url { requestedURL = url }
      current.close()
    }
    do {
      let newTab = try provider.engine(for: kind).makeTab(profile: profile, initialURL: prepareTab == nil ? requestedURL : nil)
      (newTab.delegate, content) = (presenter, .tab(newTab))
      prepareTab?(newTab)
    } catch { content = .engineUnavailable(requested: kind, error: error) }
  }
}
/// A standalone engine surface with optional controls.
public final class BrowserView: NativeLayoutView {
  private let page: BrowserPageView, toolbar: BrowserToolbar?, engine = NativeObservation()
  /// Activates the controller on attachment and follows its preferred engine.
  public init(controller: BrowserController, showsToolbar: Bool = true) {
    (page, toolbar) = (BrowserPageView(controller: controller), showsToolbar ? BrowserToolbar(controller: controller) : nil)
    super.init(frame: .zero)
    if let toolbar { addSubview(toolbar) }
    addSubview(page)
    attachmentDidChange = { [weak self] mounted in if mounted { self?.engine.bind { controller.preferences.engine } update: { _ in controller.activate() } } else { self?.engine.cancel() } }
  }
  public override func arrange(in rect: CGRect) {
    let body = safeContentRect(in: rect)
    let height = toolbar?.contentSizeThatFits(width: body.width).height ?? 0
    toolbar?.place(x: body.minX, y: body.minY, width: body.width, height: height)
    page.place(x: body.minX, y: body.minY + height, width: body.width, height: max(0, body.height - height))
  }
}
final class BrowserPageView: NativeLayoutView {
  private let controller: BrowserController, contentObservation = NativeObservation(), prompts = NativeObservation()
  private var content: BrowserPlatformView?, interstitial: BrowserMessagePanel?, blockedBanner, errorBanner: BrowserBanner?
  init(controller: BrowserController) {
    self.controller = controller
    super.init(frame: .zero)
    contentObservation.observe { [weak self] in self?.replace(controller.content) }
  }
  private func replace(_ next: BrowserController.Content) {
    prompts.cancel()
    setOverlays(certificate: nil, blocked: nil, error: nil)
    (content as? BrowserPageContainer)?.release()
    content?.removeFromSuperview()
    content = nil
    switch next {
    case .idle: break
    case .tab(let tab):
      content = BrowserPageContainer(page: tab.platformView)
      if let content { addSubview(content) }
      prompts.observe { [weak self] in self?.refresh(for: tab) }
    case .engineUnavailable(let requested, let error):
      content = BrowserMessagePanel.unavailable(requested: requested, error: error, controller: controller)
      if let content { addSubview(content) }
    }
    requestLayout()
  }
  private func refresh(for tab: any BrowserTab) {
    let presenter = controller.presenter
    setOverlays(
      certificate: presenter.interstitial(for: tab).map { prompt in BrowserMessagePanel.certificate(prompt, allowsProceeding: presenter.allowsCertificateOverrides) { presenter.resolveInterstitial(for: tab, proceed: $0) } },
      blocked: tab.state.lastBlockedPopup.map { popup in BrowserBanner(blocked: popup) { [controller] in controller.openBlockedPopup(popup) } dismiss: { tab.state.dismissBlockedPopup() } },
      error: tab.state.lastError.flatMap { $0.isCancellation ? nil : BrowserBanner(error: $0) })
  }
  private func setOverlays(certificate: BrowserMessagePanel?, blocked: BrowserBanner?, error: BrowserBanner?) {
    ([interstitial, blockedBanner, errorBanner] as [NativeView?]).forEach { $0?.removeFromSuperview() }
    (interstitial, blockedBanner, errorBanner) = (certificate, blocked, error)
    addSubviews([certificate, blocked, error].compactMap(\.self))
    requestLayout()
  }
  override func arrange(in rect: CGRect) {
    content?.place(in: rect)
    interstitial?.place(in: rect)
    if let banner = blockedBanner { placeCentered(banner, in: rect, inset: 16) { _ in 8 } }
    if let banner = errorBanner { placeCentered(banner, in: rect, inset: 32) { rect.maxY - $0.height - 16 } }
  }
}
final class BrowserPageContainer: NativeLayoutView {
  private struct Weak { weak var container: BrowserPageContainer? }
  private static var containers: [ObjectIdentifier: [Weak]] = [:]
  let page: BrowserPlatformView
  private var registered = false
  init(page: BrowserPlatformView) {
    self.page = page
    super.init(frame: .zero)
    register()
    attachmentDidChange = { [weak self] in if $0 { self?.register() } else { self?.release() } }
  }
  isolated deinit { release() }
  private func register() {
    guard !registered else { return }
    registered = true
    Self.containers[ObjectIdentifier(page), default: []].append(Weak(container: self))
    adopt()
  }
  func release() {
    guard registered else { return }
    registered = false
    let key = ObjectIdentifier(page)
    let others = (Self.containers[key] ?? []).compactMap(\.container).filter { $0 !== self }
    Self.containers[key] = others.isEmpty ? nil : others.map { Weak(container: $0) }
    if page.parentView === self { others.last?.adopt() }
  }
  private func adopt() {
    page.removeFromSuperview()
    if !bounds.isEmpty { page.place(in: bounds) }
    addSubview(page)
    requestLayout()
  }
}
package enum BrowserExternalApplication {
  nonisolated static let browserSchemes: Set<String> = ["http", "https", "file", "ftp", "data", "blob", "about", "javascript", "view-source", "filesystem", "ws", "wss", "chrome", "chrome-extension", "devtools"]
  nonisolated package static func isExternal(_ url: URL) -> Bool { url.scheme.map { !$0.isEmpty && !browserSchemes.contains($0.lowercased()) } ?? false }
  nonisolated package static func message(appName: String?, scheme: String) -> String { "This page wants to open a \(scheme): link in \(appName ?? "another app")." }
  package static func request(_ url: URL, origin: URL?, from tab: any BrowserTab, delegate: (any BrowserTabDelegate)?) {
    let scheme = url.scheme?.lowercased() ?? ""
    guard isExternal(url) else {
      tab.state.report(.featureUnsupported(feature: "Opening \(scheme): links outside", engine: tab.engineKind))
      return
    }
    let resolved = resolvedExternalApplication(for: url)
    guard resolved.available, let delegate else {
      tab.state.report(.featureUnsupported(feature: resolved.available ? "Opening \(scheme): links (no tab delegate)" : "No app opens \(scheme): links", engine: tab.engineKind))
      return
    }
    let holder = PromptHolder()
    let prompt = BrowserDialogPrompt(kind: .confirm, origin: origin, message: message(appName: resolved.name, scheme: scheme), defaultText: "") { [weak tab] accepted, _ in
      guard let tab else { return }
      if let base = holder.prompt { tab.state.remove(base) }
      guard accepted else { return }
      Task { [weak tab] in
        do { try await ExternalURLOpener.open(url) } catch { tab?.state.report(.engineError(tab?.engineKind ?? .system, message: "Could not open \(url.scheme ?? "the"): link: \(error.localizedDescription)")) }
      }
    }
    holder.prompt = prompt
    let mapped = BrowserPrompt.dialog(prompt)
    tab.state.enqueue(mapped)
    delegate.tab(tab, didRequest: mapped)
  }
  private final class PromptHolder { weak var prompt: BrowserPromptBase? }
}
