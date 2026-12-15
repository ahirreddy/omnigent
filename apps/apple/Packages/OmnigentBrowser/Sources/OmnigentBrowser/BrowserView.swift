public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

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
