public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// An extension's page, as the web's `ExtensionViewHost` shows it: a spinner while its bundle
/// loads and the page activates, the page itself once it says it is ready, and why it could not
/// start, with Retry.
public struct ExtensionPageView {
  let state: ExtensionPageState
  let channel: ExtensionFrameChannel
  let actions: ExtensionPageActions

  /// Creates the page.
  /// - Parameters:
  ///   - state: Where the page stands.
  ///   - channel: The relay to its frame.
  ///   - actions: Retry and the appearance.
  public init(
    state: ExtensionPageState, channel: ExtensionFrameChannel, actions: ExtensionPageActions
  ) {
    self.state = state
    self.channel = channel
    self.actions = actions
  }

  fileprivate var showsFrame: Bool {
    switch state.phase {
    case .activating, .ready: true
    case .loading, .failed, .notFound: false
    }
  }

  /// Builds an extension page with loading, retry and active states.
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
    if input.showsFrame, let hostPage = state.hostPage {
      if mounted != state.mountID || channel !== input.channel {
        mounted = state.mountID
        channel = input.channel
        let frame = ExtensionFrameView(
          hostPage: hostPage, title: state.title, channel: input.channel)
        frameSlot.content = frame.makeView(in: context).named("extension-page-frame")
      }
    } else {
      mounted = nil
      channel = nil
      frameSlot.content = nil
    }
    overlay.isHidden = state.phase == .ready
    switch state.phase {
    case .loading, .activating:
      let spinner = inspectorSpinner()
      spinner.describeContent("Loading extension")
      let cover = NativeStack(.vertical, alignment: .center)
      cover.backdrop = ThemeBackdrop(.canvas, in: context)
      cover.appendSpace()
      cover.append(spinner)
      cover.appendSpace()
      overlay.content = cover.named("extension-page-loading")
    case .ready:
      overlay.content = nil
    case .failed(let message):
      overlay.content = unavailable(
        state.failureTitle, message: message, symbol: "exclamationmark.triangle",
        retry: input.actions.retry, in: context
      ).named("extension-page-error")
    case .notFound:
      overlay.content = unavailable(
        "Page not found",
        message: "The URL you followed doesn’t match any route in this app.",
        symbol: "puzzlepiece.extension",
        in: context
      ).named("extension-page-not-found")
    }
    if reported != context.colorScheme {
      reported = context.colorScheme
      input.actions.themeChanged(context.isDark)
    }
  }

  private func unavailable(
    _ title: String, message: String, symbol: String,
    retry: (@MainActor () -> Void)? = nil, in context: NativeViewContext
  ) -> NativeView {
    let body = NativeStack(
      spacing: Theme.Spacing.medium, insets: .init(Theme.Spacing.large), alignment: .center)
    body.append(contentIcon(symbol, size: 36))
    body.append(context.formHeading(title))
    body.append(contentLabel(message, font: context.font(.body), color: .secondaryText))
    if let retry {
      body.append(ContentAction("Retry", in: context, action: retry).named("extension-page-retry"))
    }
    return NativeScrollPane(content: body, centersShortContent: true)
  }
}
