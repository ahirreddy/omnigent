public import Foundation
public import Observation
public import OmnigentPlatform

#if os(macOS)
  internal import AppKit
#else
  internal import UIKit
#endif

/// Owns the tab for one browser surface and handles engine selection and failure.
///
/// The controller never swaps engines on its own. If the preferred engine cannot start, the
/// content becomes `.engineUnavailable` until the user picks another engine.
@Observable
public final class BrowserController {
  /// What the browser surface should display.
  public enum Content {
    /// Not activated yet.
    case idle
    /// A live tab.
    case tab(any BrowserTab)
    /// The requested engine could not provide a tab.
    case engineUnavailable(requested: BrowserEngineKind, error: BrowserError)
  }

  /// Engine preference shared with settings.
  public let preferences: BrowserPreferences
  /// Storage profile for every tab this controller creates.
  public let profile: BrowserProfile
  @ObservationIgnored private let provider: any BrowserEngineProvider
  /// Answers the prompts, popups and downloads of this controller's tabs.
  public let presenter: BrowserPromptPresenter

  /// The engine this surface keeps whatever the preference, e.g. Chromium for a tab an agent
  /// drives over DevTools; `nil` follows the preference. Choosing an engine clears it.
  public private(set) var pinnedEngine: BrowserEngineKind?
  /// Current content.
  public private(set) var content: Content = .idle
  /// The URL to restore when a tab is (re)created.
  public private(set) var requestedURL: URL?
  /// Gives a new tab its first content instead of loading `requestedURL` (session restore,
  /// carrying history across an engine switch). Called after the tab is installed.
  @ObservationIgnored public var prepareTab: ((any BrowserTab) -> Void)?
  /// Called with the tab an engine switch or retry is about to close.
  @ObservationIgnored public var willReplaceTab: ((any BrowserTab) -> Void)?

  /// Creates a controller. Call `activate()` to create the first tab.
  public init(
    profile: BrowserProfile,
    preferences: BrowserPreferences,
    provider: any BrowserEngineProvider,
    initialURL: URL?,
    presenter: BrowserPromptPresenter = .shared,
    pinnedEngine: BrowserEngineKind? = nil
  ) {
    self.profile = profile
    self.preferences = preferences
    self.provider = provider
    self.presenter = presenter
    self.pinnedEngine = pinnedEngine
    requestedURL = initialURL
  }

  /// Wraps a tab that already exists, such as a popup a page opened.
  public init(
    adopting tab: any BrowserTab, preferences: BrowserPreferences,
    provider: any BrowserEngineProvider, presenter: BrowserPromptPresenter = .shared
  ) {
    profile = tab.profile
    self.preferences = preferences
    self.provider = provider
    self.presenter = presenter
    requestedURL = tab.state.url
    tab.delegate = presenter
    content = .tab(tab)
  }

  /// Opens a popup the policy blocked, in a new tab without an opener.
  public func openBlockedPopup(_ popup: BrowserBlockedPopup) {
    guard let opener = tab, let url = popup.url else { return }
    opener.state.dismissBlockedPopup()
    do {
      let engine = try provider.engine(for: opener.engineKind)
      let newTab = try engine.makeTab(profile: profile, initialURL: url)
      newTab.popupPolicy = opener.popupPolicy
      presenter.tab(
        opener,
        didOpen: BrowserPopup(
          tab: newTab, opener: opener, targetURL: url, disposition: .foregroundTab,
          requestedSize: nil))
    } catch {
      opener.state.report(error)
    }
  }

  /// The live tab, if any.
  public var tab: (any BrowserTab)? {
    if case .tab(let tab) = content { return tab }
    return nil
  }

  /// The engine of the live tab, or the one that failed.
  public var activeEngine: BrowserEngineKind? {
    switch content {
    case .idle: nil
    case .tab(let tab): tab.engineKind
    case .engineUnavailable(let requested, _): requested
    }
  }

  /// Availability of an engine, for pickers and settings.
  public func availability(of kind: BrowserEngineKind) -> BrowserEngineAvailability {
    provider.availability(of: kind)
  }

  /// Engines this build offers, in display order.
  public var offeredEngines: [BrowserEngineKind] { provider.offeredEngines }

  /// The engine new tabs use: the pinned one, else the preference.
  public var wantedEngine: BrowserEngineKind { pinnedEngine ?? preferences.engine }

  /// Creates a tab for the wanted engine if none matches it yet.
  public func activate() {
    let wanted = wantedEngine
    if activeEngine == wanted, case .tab = content {
      return
    }
    replaceTab(with: wanted)
  }

  /// Persists `kind` as the preferred engine, unpins, and rebuilds the tab at the current URL.
  public func switchEngine(to kind: BrowserEngineKind) {
    preferences.engine = kind
    pinnedEngine = nil
    replaceTab(with: kind)
  }

  /// Retries the wanted engine after a failure.
  public func retry() {
    replaceTab(with: wantedEngine)
  }

  /// Loads `url` in the live tab, or remembers it for the next tab.
  public func load(_ url: URL) {
    requestedURL = url
    tab?.load(url)
  }

  /// Parses user input from an address field and loads it.
  /// - Throws: `BrowserError.invalidURL` when the text cannot be a URL.
  public func load(addressText: String) throws(BrowserError) {
    load(try Self.url(fromAddressText: addressText))
  }

  /// Closes the live tab.
  public func close() {
    tab?.close()
    content = .idle
  }

  /// Turns address-bar text into a URL, adding `https://` when no scheme is given.
  public nonisolated static func url(fromAddressText text: String) throws(BrowserError) -> URL {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, !trimmed.contains(" ") else {
      throw .invalidURL(text)
    }
    let candidate =
      trimmed.contains("://") || trimmed.hasPrefix("about:")
        || trimmed.hasPrefix("data:") ? trimmed : "https://\(trimmed)"
    guard let url = URL(string: candidate), url.scheme != nil else {
      throw .invalidURL(text)
    }
    return url
  }

  private func replaceTab(with kind: BrowserEngineKind) {
    if let current = tab {
      willReplaceTab?(current)
      if let url = current.state.url {
        requestedURL = url
      }
      current.close()
    }
    do {
      let engine = try provider.engine(for: kind)
      let newTab = try engine.makeTab(
        profile: profile, initialURL: prepareTab == nil ? requestedURL : nil)
      newTab.delegate = presenter
      content = .tab(newTab)
      prepareTab?(newTab)
    } catch {
      content = .engineUnavailable(requested: kind, error: error)
    }
  }
}

/// A standalone engine surface with optional controls.
public final class BrowserView: NativeLayoutView {
  private let page: BrowserPageView
  private let toolbar: BrowserToolbar?
  private let engine = NativeObservation()

  /// Activates the controller on attachment and follows its preferred engine.
  public init(controller: BrowserController, showsToolbar: Bool = true) {
    page = BrowserPageView(controller: controller)
    toolbar = showsToolbar ? BrowserToolbar(controller: controller) : nil
    super.init(frame: .zero)
    if let toolbar { addSubview(toolbar) }
    addSubview(page)
    attachmentDidChange = { [weak self] mounted in
      guard let self else { return }
      if mounted {
        engine.bind {
          controller.preferences.engine
        } update: { _ in
          controller.activate()
        }
      } else {
        engine.cancel()
      }
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  /// Only the toolbar reserves space above the active engine.
  public override func arrange(in rect: CGRect) {
    #if os(macOS)
      let body = rect
    #else
      let body = rect.inset(by: safeAreaInsets)
    #endif
    let height = toolbar?.contentSizeThatFits(width: body.width).height ?? 0
    toolbar?.place(in: CGRect(x: body.minX, y: body.minY, width: body.width, height: height))
    page.place(
      in: CGRect(
        x: body.minX, y: body.minY + height, width: body.width, height: max(0, body.height - height)
      ))
  }
}

/// Swaps engines independently of the transient UI above them.
final class BrowserPageView: NativeLayoutView {
  private let controller: BrowserController
  private let contentObservation = NativeObservation()
  private let prompts = NativeObservation()
  private var content: BrowserPlatformView?
  private var interstitial: BrowserMessagePanel?
  private var blockedBanner: BrowserBanner?
  private var errorBanner: BrowserBanner?

  init(controller: BrowserController) {
    self.controller = controller
    super.init(frame: .zero)
    contentObservation.observe { [weak self] in self?.replace(controller.content) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  private func replace(_ next: BrowserController.Content) {
    prompts.cancel()
    setOverlays(certificate: nil, blocked: nil, error: nil)
    (content as? BrowserPageContainer)?.release()
    content?.removeFromSuperview()
    content = nil
    switch next {
    case .idle: break
    case .tab(let tab):
      let page = BrowserPageContainer(page: tab.platformView)
      content = page
      addSubview(page)
      prompts.observe { [weak self] in self?.refresh(for: tab) }
    case .engineUnavailable(let requested, let error):
      let panel = BrowserMessagePanel.unavailable(
        requested: requested, error: error, controller: controller)
      content = panel
      addSubview(panel)
    }
    requestLayout()
  }

  private func refresh(for tab: any BrowserTab) {
    let presenter = controller.presenter
    let certificate = presenter.interstitial(for: tab).map { prompt in
      BrowserMessagePanel.certificate(
        prompt, allowsProceeding: presenter.allowsCertificateOverrides
      ) { proceed in
        presenter.resolveInterstitial(for: tab, proceed: proceed)
      }
    }
    let blocked = tab.state.lastBlockedPopup.map { popup in
      BrowserBanner(blocked: popup) { [controller] in
        controller.openBlockedPopup(popup)
      } dismiss: {
        tab.state.dismissBlockedPopup()
      }
    }
    let error = tab.state.lastError.flatMap { $0.isCancellation ? nil : BrowserBanner(error: $0) }
    setOverlays(certificate: certificate, blocked: blocked, error: error)
  }

  private func setOverlays(
    certificate: BrowserMessagePanel?, blocked: BrowserBanner?, error: BrowserBanner?
  ) {
    interstitial?.removeFromSuperview()
    blockedBanner?.removeFromSuperview()
    errorBanner?.removeFromSuperview()
    interstitial = certificate
    blockedBanner = blocked
    errorBanner = error
    if let certificate { addSubview(certificate) }
    if let blocked { addSubview(blocked) }
    if let error { addSubview(error) }
    requestLayout()
  }

  override func arrange(in rect: CGRect) {
    content?.place(in: rect)
    interstitial?.place(in: rect)
    if let banner = blockedBanner {
      let size = banner.contentSizeThatFits(width: max(1, rect.width - 16))
      banner.place(
        in: CGRect(x: rect.midX - size.width / 2, y: 8, width: size.width, height: size.height))
    }
    if let banner = errorBanner {
      let size = banner.contentSizeThatFits(width: max(1, rect.width - 32))
      banner.place(
        in: CGRect(
          x: rect.midX - size.width / 2, y: rect.maxY - size.height - 16, width: size.width,
          height: size.height))
    }
  }
}

/// Holds a tab's page view for one host. A rebuild can briefly make a second host for the same
/// tab, which takes the page; when that host goes, the page returns to a host still in use
/// instead of leaving the screen blank.
final class BrowserPageContainer: NativeLayoutView {
  private struct Weak { weak var container: BrowserPageContainer? }
  /// Each page's containers, the newest last.
  private static var containers: [ObjectIdentifier: [Weak]] = [:]

  let page: BrowserPlatformView
  private var registered = false

  init(page: BrowserPlatformView) {
    self.page = page
    super.init(frame: .zero)
    register()
    attachmentDidChange = { [weak self] mounted in
      if mounted { self?.register() } else { self?.release() }
    }
  }

  isolated deinit { release() }

  private func register() {
    guard !registered else { return }
    registered = true
    Self.containers[ObjectIdentifier(page), default: []].append(Weak(container: self))
    adopt()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  /// Leaves the page's containers, handing the page to the newest other one.
  func release() {
    guard registered else { return }
    registered = false
    let key = ObjectIdentifier(page)
    let others = (Self.containers[key] ?? []).compactMap(\.container).filter { $0 !== self }
    Self.containers[key] = others.isEmpty ? nil : others.map { Weak(container: $0) }
    if page.superview === self { others.last?.adopt() }
  }

  private func adopt() {
    page.removeFromSuperview()
    page.pinToBrowserBounds(of: self)
  }
}

/// Links with schemes no engine renders (Okta Verify's `com-okta-authenticator:`, `zoommtg:`,
/// `mailto:`) leave the browser for the app that registered them, after the user confirms. Agent
/// tabs never confirm, so they never launch apps.
package enum BrowserExternalApplication {
  /// Schemes that stay in the browser, even when an engine reports them as unhandled.
  nonisolated static let browserSchemes: Set<String> = [
    "http", "https", "file", "ftp", "data", "blob", "about", "javascript", "view-source",
    "filesystem", "ws", "wss", "chrome", "chrome-extension", "devtools",
  ]

  /// Whether `url` should be handed to another app.
  nonisolated package static func isExternal(_ url: URL) -> Bool {
    guard let scheme = url.scheme?.lowercased(), !scheme.isEmpty else { return false }
    return !browserSchemes.contains(scheme)
  }

  /// What the confirmation says.
  nonisolated package static func message(appName: String?, scheme: String) -> String {
    guard let appName else {
      return "This page wants to open a \(scheme): link in another app."
    }
    return "This page wants to open a \(scheme): link in \(appName)."
  }

  /// Asks through `delegate`, then opens `url`. Reports on `tab` when nothing can open it or
  /// nobody can ask.
  package static func request(
    _ url: URL, origin: URL?, from tab: any BrowserTab, delegate: (any BrowserTabDelegate)?
  ) {
    let scheme = url.scheme?.lowercased() ?? ""
    guard isExternal(url) else {
      tab.state.report(
        .featureUnsupported(feature: "Opening \(scheme): links outside", engine: tab.engineKind))
      return
    }
    #if os(macOS)
      guard let appURL = NSWorkspace.shared.urlForApplication(toOpen: url) else {
        tab.state.report(
          .featureUnsupported(feature: "No app opens \(scheme): links", engine: tab.engineKind))
        return
      }
      let bundle = Bundle(url: appURL)
      let appName: String? =
        bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
        ?? bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String
        ?? appURL.deletingPathExtension().lastPathComponent
    #else
      let appName: String? = nil
    #endif
    guard let delegate else {
      tab.state.report(
        .featureUnsupported(
          feature: "Opening \(scheme): links (no tab delegate)", engine: tab.engineKind))
      return
    }
    let holder = PromptHolder()
    let prompt = BrowserDialogPrompt(
      kind: .confirm, origin: origin, message: message(appName: appName, scheme: scheme),
      defaultText: ""
    ) { [weak tab] accepted, _ in
      guard let tab else { return }
      if let base = holder.prompt { tab.state.remove(base) }
      guard accepted else { return }
      open(url, reportingTo: tab)
    }
    holder.prompt = prompt
    let mapped = BrowserPrompt.dialog(prompt)
    tab.state.enqueue(mapped)
    delegate.tab(tab, didRequest: mapped)
  }

  private static func open(_ url: URL, reportingTo tab: any BrowserTab) {
    Task { [weak tab] in
      do {
        #if os(macOS)
          _ = try await NSWorkspace.shared.open(url, configuration: NSWorkspace.OpenConfiguration())
        #else
          guard await UIApplication.shared.open(url) else {
            throw CocoaError(.fileReadUnsupportedScheme)
          }
        #endif
      } catch {
        tab?.state.report(
          .engineError(
            tab?.engineKind ?? .system,
            message: "Could not open \(url.scheme ?? "the"): link: \(error.localizedDescription)"))
      }
    }
  }

  /// Lets the answer closure find its own prompt.
  private final class PromptHolder {
    weak var prompt: BrowserPromptBase?
  }
}
