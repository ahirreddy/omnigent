public import Foundation
public import OmnigentPlatform
import WebKit

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Relays lifecycle events and JSON messages between an extension frame and its host.
@MainActor
public final class ExtensionFrameChannel {
  /// The frame loaded for the first time and is ready for `init`.
  public var loaded: () -> Void = {}
  /// The frame loaded again unexpectedly.
  public var reloaded: () -> Void = {}
  /// The web content process terminated.
  public var stopped: () -> Void = {}
  /// A JSON message received from the extension.
  public var received: (String) -> Void = { _ in }
  weak var webView: WKWebView?

  /// Creates an extension frame channel.
  public init() {}

  /// Sends the `init` message to the extension and returns whether initialization succeeded.
  public func start(_ message: String) async -> Bool {
    guard let webView else { return false }
    let value = try? await webView.callAsyncJavaScript(
      "return window.__omnigentHost.init(text) === true", arguments: ["text": message], in: nil,
      contentWorld: .page)
    return value as? Bool ?? false
  }

  /// Sends a JSON message to the extension in order.
  public func send(_ message: String) {
    guard let webView, let literal = Self.literal(message) else { return }
    webView.evaluateJavaScript("window.__omnigentHost.post(\(literal))") { _, _ in }
  }

  /// Closes the extension's end of the channel.
  public func close() {
    webView?.evaluateJavaScript("window.__omnigentHost && window.__omnigentHost.close()") { _, _ in
    }
  }

  nonisolated static func literal(_ text: String) -> String? {
    (try? JSONEncoder().encode(text)).flatMap { String(bytes: $0, encoding: .utf8) }
  }

  func receive(_ body: Any) {
    guard let fields = body as? [String: Any], let kind = fields["kind"] as? String else { return }
    switch kind {
    case "loaded": loaded()
    case "reloaded": reloaded()
    case "message":
      if let text = fields["text"] as? String { received(text) }
    default: break
    }
  }
}

struct ExtensionFrameView: NativeControlConfiguration {
  static let handlerName = "omnigentExtension"
  typealias Coordinator = ExtensionFrameCoordinator
  typealias Control = WKWebView

  let hostPage: String
  let title: String
  let channel: ExtensionFrameChannel

  func makeCoordinator() -> ExtensionFrameCoordinator {
    ExtensionFrameCoordinator(channel: channel)
  }

  func makeControl(context: Context) -> WKWebView {
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
    configuration.userContentController.add(
      ExtensionMessageProxy(coordinator: context.coordinator), name: Self.handlerName)
    let view = WKWebView(frame: .zero, configuration: configuration)
    (view.navigationDelegate, view.uiDelegate) = (context.coordinator, context.coordinator)
    view.configureAccessibility(label: title)
    view.makeTransparentDrawing()
    channel.webView = view
    view.loadHTMLString(hostPage, baseURL: nil)
    return view
  }

  func refresh(_ view: WKWebView, context: Context) {}

  static func releaseControl(_ view: WKWebView, coordinator: ExtensionFrameCoordinator) {
    view.configuration.userContentController.removeScriptMessageHandler(forName: handlerName)
    (view.navigationDelegate, view.uiDelegate) = (nil, nil)
    view.stopLoading()
  }
}

final class ExtensionFrameCoordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
  let channel: ExtensionFrameChannel
  init(channel: ExtensionFrameChannel) { self.channel = channel }

  func receive(_ message: WKScriptMessage) {
    if message.frameInfo.isMainFrame { channel.receive(message.body) }
  }

  func webView(
    _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
    decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
  ) {
    decisionHandler(navigationAction.request.url?.scheme == "about" ? .allow : .cancel)
  }

  func webView(
    _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
    for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures
  ) -> WKWebView? {
    nil
  }

  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { channel.stopped() }
}

private final class ExtensionMessageProxy: NSObject, WKScriptMessageHandler {
  weak var coordinator: ExtensionFrameCoordinator?
  init(coordinator: ExtensionFrameCoordinator) { self.coordinator = coordinator }

  func userContentController(
    _ userContentController: WKUserContentController, didReceive message: WKScriptMessage
  ) {
    coordinator?.receive(message)
  }
}

/// Hosts an extension page's loading, active, not-found, and retry states.
public struct ExtensionPageView {
  let state: ExtensionPageState
  let channel: ExtensionFrameChannel
  let actions: ExtensionPageActions

  /// Creates the extension page with its current phase, relay channel, and actions.
  public init(
    state: ExtensionPageState, channel: ExtensionFrameChannel, actions: ExtensionPageActions
  ) {
    (self.state, self.channel, self.actions) = (state, channel, actions)
  }

  /// Builds an extension page with loading, retry, and active states.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let page = ExtensionPageContent(frame: .zero)
    update(page, in: context)
    return page
  }

  /// Updates the frame and its status as the extension loads or fails.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? ExtensionPageContent)?.show(self, in: context)
  }
}

private final class ExtensionPageContent: NativeLayoutView {
  private let frameSlot = NativeSlot()
  private let overlay = NativeSlot()
  private var mounted: String?
  private weak var channel: ExtensionFrameChannel?
  private var reported: InterfaceScheme?

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(frameSlot)
    addSubview(overlay)
  }

  func show(_ input: ExtensionPageView, in context: NativeViewContext) {
    let state = input.state
    describeContent(state.title)
    if state.phase == .activating || state.phase == .ready, let hostPage = state.hostPage {
      if mounted != state.mountID || channel !== input.channel {
        (mounted, channel) = (state.mountID, input.channel)
        frameSlot.content = ExtensionFrameView(
          hostPage: hostPage, title: state.title, channel: input.channel
        ).makeView(in: context).named("extension-page-frame")
      }
    } else {
      (mounted, channel, frameSlot.content) = (nil, nil, nil)
    }
    switch state.phase {
    case .loading, .activating:
      let spinner = NativeSpinner(size: .small)
      spinner.configureAccessibility(label: "Loading extension")
      let cover = NativeStack.column(spacing: 0, alignment: .center)
      cover.backdrop = ThemeBackdrop(.canvas, in: context)
      cover.appendSpace()
      cover.append(spinner)
      cover.appendSpace()
      overlay.display(cover.named("extension-page-loading"))
    case .ready: overlay.display(nil)
    case .failed(let message):
      overlay.display(
        contentErrorState(
          symbol: "exclamationmark.triangle", title: state.failureTitle, message: message,
          retryID: "extension-page-retry", in: context, retry: input.actions.retry
        ).named("extension-page-error"))
    case .notFound:
      overlay.display(
        contentErrorState(
          symbol: "puzzlepiece.extension", title: "Page not found",
          message: "The URL you followed doesn’t match any route in this app.", in: context
        ).named("extension-page-not-found"))
    }
    if reported != context.colorScheme {
      reported = context.colorScheme
      input.actions.themeChanged(context.isDark)
    }
  }
}
