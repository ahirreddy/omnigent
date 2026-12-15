import Accessibility
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// What the window's connection line says while the server cannot be reached, and for a moment
/// once it is back.
nonisolated public enum ConnectionBannerState: Hashable, Sendable {
  /// The live connection dropped and is being restored on its own; `detail` says why.
  case reconnecting(detail: String?)
  /// Retrying stopped, or the server could not be reached; Retry tries again.
  case unreachable(detail: String?)
  /// The connection is back: shown briefly, then gone.
  case reconnected

  /// The line's headline.
  public var title: String {
    switch self {
    case .reconnecting: "Connection lost. Reconnecting\u{2026}"
    case .unreachable: "Can\u{2019}t reach the server"
    case .reconnected: "Reconnected"
    }
  }

  /// Why, when known.
  public var detail: String? {
    switch self {
    case .reconnecting(let detail), .unreachable(let detail): detail
    case .reconnected: nil
    }
  }

  /// What VoiceOver hears when the line appears or changes kind.
  public var announcement: String {
    switch self {
    case .reconnecting: "Connection lost. Reconnecting."
    case .unreachable: "Can\u{2019}t reach the server."
    case .reconnected: "Reconnected"
    }
  }

  /// The line's kind, which changing announces again; a new reason or attempt does not.
  var kind: Int {
    switch self {
    case .reconnecting: 0
    case .unreachable: 1
    case .reconnected: 2
    }
  }
}

/// The connection line above the detail: a quiet bar while reconnecting, an orange one with
/// Retry when the server can't be reached, and a green "Reconnected" that the caller removes
/// after a moment. Each new kind is announced to VoiceOver.
public struct ConnectionStatusBanner {
  fileprivate let state: ConnectionBannerState
  fileprivate let retry: (@MainActor () -> Void)?

  /// Creates the line.
  /// - Parameters:
  ///   - state: What it says.
  ///   - retry: Tries the server now; shown while it is not back.
  public init(state: ConnectionBannerState, retry: (@MainActor () -> Void)? = nil) {
    self.state = state
    self.retry = retry
  }

  /// Creates the connection line in the originating window.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let line = ConnectionLine(frame: .zero)
    line.show(self, in: context)
    return line
  }

  /// Reuses the controls; only a new kind of status triggers an announcement.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? ConnectionLine)?.show(self, in: context)
  }

  fileprivate var identifier: String {
    switch state {
    case .reconnecting: "connection.reconnecting"
    case .unreachable: "connection.unreachable"
    case .reconnected: "connection.reconnected"
    }
  }
}

private final class ConnectionLine: NativeSlot {
  private let line = NativeStack(
    .horizontal, spacing: Theme.Spacing.small,
    insets: .init(horizontal: 12, vertical: 6))
  private let label = contentLabel("", font: .preferredFont(forTextStyle: .callout))
  private let detail = contentLabel(
    "", font: .preferredFont(forTextStyle: .caption1),
    color: .secondaryText, lines: 2)
  private let icon = NativeSlot(frame: .zero)
  private let retry = ContentAction("Retry Now", in: .init()) {}
  private var status: ConnectionBannerState?

  override init(frame: CGRect) {
    super.init(frame: frame)
    content = line
    line.append(icon)
    line.append(NativeStack(spacing: 1, views: [label, detail]), share: 1)
    line.append(retry.named("connection.retry"))
    attachmentDidChange = { [weak self] attached in
      if attached { self?.announce() }
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func show(_ source: ConnectionStatusBanner, in context: NativeViewContext) {
    let state = source.state
    let changedKind = status?.kind != state.kind
    status = state
    identify(source.identifier)
    label.setContent(state.title)
    label.font = context.font(.callout, weight: .medium)
    detail.setContent(state.detail ?? "")
    detail.font = context.font(.caption1)
    detail.isHidden = state.detail == nil
    retry.isHidden = source.retry == nil || state == .reconnected
    retry.isEnabled = context.isEnabled
    retry.invoke = source.retry ?? {}
    let tint: NativeColor
    switch state {
    case .reconnecting:
      if changedKind { icon.content = progress() }
      tint = .clear
    case .unreachable:
      icon.content = contentIcon("wifi.exclamationmark", color: Theme.warning.resolve(in: context))
      tint = .systemOrange
    case .reconnected:
      icon.content = contentIcon("checkmark.circle.fill", color: Theme.success.resolve(in: context))
      tint = .systemGreen
    }
    let bar = (line.backdrop as? ThemeBackdrop) ?? ThemeBackdrop(.bar, in: context)
    bar.configure(.bar, in: context)
    line.backdrop = bar
    #if os(macOS)
      bar.layer?.backgroundColor = tint.applyingOpacity(0.1).cgColor
      let attached = unsafe window != nil
    #else
      bar.backgroundColor = tint.applyingOpacity(0.1)
      let attached = window != nil
    #endif
    if changedKind && attached { announce() }
    line.invalidateMeasurement()
  }

  private func announce() {
    guard let status else { return }
    AccessibilityNotification.Announcement(status.announcement).post()
  }

  private func progress() -> NativeView {
    #if os(macOS)
      let spinner = NSProgressIndicator()
      spinner.style = .spinning
      spinner.controlSize = .small
      spinner.setAccessibilityElement(false)
      spinner.startAnimation(nil)
    #else
      let spinner = UIActivityIndicatorView(style: .medium)
      spinner.isAccessibilityElement = false
      spinner.startAnimating()
    #endif
    return spinner
  }
}
