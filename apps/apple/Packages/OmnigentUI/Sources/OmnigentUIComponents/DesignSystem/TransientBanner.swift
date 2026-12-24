import Accessibility
public import Foundation
public import OmnigentPlatform
import QuartzCore

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Connection status line shown while reconnecting, unreachable, or freshly reconnected.
nonisolated public enum ConnectionBannerState: Hashable, Sendable {
  /// Connection dropped and is automatically restoring; optional detail explains why.
  case reconnecting(detail: String?)
  /// Server could not be reached and Retry is offered.
  case unreachable(detail: String?)
  /// Connection restored; shown briefly before hiding.
  case reconnected

  /// Banner headline.
  public var title: String {
    switch self {
    case .reconnecting: "Connection lost. Reconnecting\u{2026}"
    case .unreachable: "Can\u{2019}t reach the server"
    case .reconnected: "Reconnected"
    }
  }

  /// Optional reason detail.
  public var detail: String? {
    switch self {
    case .reconnecting(let detail), .unreachable(let detail): detail
    case .reconnected: nil
    }
  }

  /// VoiceOver announcement posted when the status kind changes.
  public var announcement: String {
    switch self {
    case .reconnecting: "Connection lost. Reconnecting."
    case .unreachable: "Can\u{2019}t reach the server."
    case .reconnected: "Reconnected"
    }
  }

  var kind: Int {
    switch self {
    case .reconnecting: 0
    case .unreachable: 1
    case .reconnected: 2
    }
  }
}

/// Connection status bar displayed above detail panes, announcing kind transitions to VoiceOver.
public struct ConnectionStatusBanner {
  fileprivate let state: ConnectionBannerState
  fileprivate let retry: (@MainActor () -> Void)?

  /// Creates the connection status banner.
  public init(state: ConnectionBannerState, retry: (@MainActor () -> Void)? = nil) {
    self.state = state
    self.retry = retry
  }

  /// Creates the connection status banner view.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let line = ConnectionLine(frame: .zero)
    line.show(self, in: context)
    return line
  }

  /// Updates an existing banner view in place.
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
    .horizontal, spacing: Theme.Spacing.small, insets: ContentInsets(horizontal: 12, vertical: 6))
  private let label = contentLabel("", font: .preferredFont(forTextStyle: .callout))
  private let detail = contentLabel(
    "", font: .preferredFont(forTextStyle: .caption1), color: .secondaryText, lines: 2)
  private let icon = NativeSlot(frame: .zero)
  private let retry = ContentAction("Retry Now", in: NativeViewContext()) {}
  private var status: ConnectionBannerState?

  override init(frame: CGRect) {
    super.init(frame: frame)
    content = line
    line.append(icon)
    line.append(NativeStack(spacing: 1, views: [label, detail]), share: 1)
    line.append(retry.named("connection.retry"))
    attachmentDidChange = { [weak self] attached in if attached { self?.announce() } }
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
      if changedKind {
        let spinner = NativeSpinner(size: .small)
        spinner.configureAccessibility(isElement: false)
        icon.content = spinner
      }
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
    bar.setSurface(background: tint.applyingOpacity(0.1))
    if changedKind && isAttachedToWindow { announce() }
    line.invalidateMeasurement()
  }

  private func announce() {
    guard let status else { return }
    AccessibilityNotification.Announcement(status.announcement).post()
  }
}

/// Short confirmation toast, optionally offering one action button.
nonisolated public struct TransientBanner: Hashable, Sendable, Identifiable {
  /// Unique token restarting the timer when identical messages repeat.
  public var id = UUID()
  /// Confirmation message text.
  public var message: String
  /// Optional action button title.
  public var actionTitle: String?
  /// Optional SF Symbol overriding the presenter's default icon.
  public var symbol: String?
  /// Keeps the banner on screen until cleared or dismissed.
  public var persists = false

  /// Creates a transient banner.
  public init(message: String, actionTitle: String? = nil) {
    self.message = message
    self.actionTitle = actionTitle
  }
}

extension NativeView {
  /// Overlays a transient confirmation toast without intercepting input outside it.
  public func transientBanner(
    _ banner: NativeValue<TransientBanner?>, in context: NativeViewContext,
    duration: Duration? = .seconds(4), symbol: String = "checkmark.circle",
    dismissible: Bool = false, action: (@MainActor (TransientBanner) -> Void)? = nil
  ) -> NativeView {
    TransientBannerPresenter(
      content: self, banner: banner, context: context, duration: duration,
      symbol: symbol, dismissible: dismissible, action: action)
  }
}

final class TransientBannerPresenter: NativeSlot {
  private let banner: NativeValue<TransientBanner?>
  private let action: (@MainActor (TransientBanner) -> Void)?
  private let duration: Duration?
  private let symbol: String
  private let dismissible: Bool
  private let observation = NativeObservation()
  private var timer: Task<Void, Never>?
  private var displayed: TransientBanner?
  private var bar: NativeStack?
  var context: NativeViewContext

  init(
    content: NativeView?, banner: NativeValue<TransientBanner?>, context: NativeViewContext,
    duration: Duration? = .seconds(4), symbol: String = "checkmark.circle",
    dismissible: Bool = false, action: (@MainActor (TransientBanner) -> Void)? = nil
  ) {
    self.banner = banner
    self.action = action
    self.duration = duration
    self.symbol = symbol
    self.dismissible = dismissible
    self.context = context
    super.init(frame: .zero)
    self.content = content
    attachmentDidChange = { [weak self] mounted in
      guard let self else { return }
      if mounted {
        observation.bind({ banner.value }, update: { [weak self] in self?.display($0) })
      } else {
        observation.cancel()
        display(nil)
      }
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  deinit { timer?.cancel() }

  override func arrange(in rect: CGRect) {
    content?.place(in: rect)
    guard let bar else { return }
    let margin = Theme.Spacing.large
    let width = min(max(0, rect.width - 2 * margin), bar.contentSizeThatFits().width)
    let height = bar.contentSizeThatFits(width: width).height
    bar.place(
      x: rect.midX - width / 2, y: max(0, rect.maxY - margin - height), width: width, height: height
    )
  }

  func display(_ current: TransientBanner?) {
    guard current != displayed else { return }
    displayed = current
    timer?.cancel()
    bar?.removeFromSuperview()
    bar = nil
    guard let current else { return }
    let row = NativeStack(
      .horizontal, spacing: Theme.Spacing.medium,
      insets: ContentInsets(horizontal: Theme.Spacing.large, vertical: Theme.Spacing.small))
    row.append(contentIcon(current.symbol ?? symbol))
    row.append(contentLabel(current.message, font: context.font(.callout)), share: 1)
    if let title = current.actionTitle, let action {
      let button = ContentAction(title, in: context) { [weak self] in
        action(current)
        self?.hide(current)
      }
      row.append(button.named("transient-banner-action"))
    }
    if dismissible {
      let close = ContentAction("Dismiss", symbol: "xmark", iconOnly: true, in: context) {
        [weak self] in self?.hide(current)
      }
      row.append(close.named("transient-banner-dismiss"))
    }
    row.backdrop = ThemeBackdrop(.glass(), in: context, radius: 24)
    bar = row.named("transient-banner")
    addSubview(row)
    requestLayout()
    animate(row)
    AccessibilityNotification.Announcement(current.message).post()
    guard !current.persists, let duration else { return }
    timer = Task { [weak self] in
      do { try await Task.sleep(for: Theme.Timing.pause(duration)) } catch { return }
      self?.hide(current)
    }
  }

  private func animate(_ row: NativeStack) {
    guard !context.accessibilityReduceMotion, Theme.Motion.feedback > 0 else { return }
    #if os(macOS)
      row.wantsLayer = true
      guard let layer = row.layer else { return }
    #else
      let layer = row.layer
    #endif
    let fade = CABasicAnimation(keyPath: "opacity")
    fade.fromValue = 0
    fade.toValue = 1
    let slide = CABasicAnimation(keyPath: "transform.translation.y")
    slide.fromValue = Theme.Spacing.large
    slide.toValue = 0
    let group = CAAnimationGroup()
    group.animations = [slide, fade]
    group.duration = Theme.Motion.feedback
    group.timingFunction = CAMediaTimingFunction(name: .easeOut)
    layer.add(group, forKey: "banner-enter")
  }

  private func hide(_ current: TransientBanner) {
    guard banner.value?.id == current.id else { return }
    banner.value = nil
    display(nil)
  }
}

/// Copies text to the pasteboard and shows a confirmation banner when inside a host.
public struct CopyAction: Equatable {
  let presenter: CopyConfirmationPresenter?

  /// Copies `text` and displays `confirmation`.
  @MainActor public func callAsFunction(_ text: String, confirmation: String) {
    Pasteboard.copy(text)
    presenter?.confirm?(confirmation)
  }

  func filePath(_ text: String) {
    let accepted = Pasteboard.write(text)
    presenter?.confirm?(accepted ? "Copied path" : "Couldn't copy the path")
  }

  /// Equal when backed by the same window presenter.
  public static func == (lhs: Self, rhs: Self) -> Bool { lhs.presenter === rhs.presenter }
}

@MainActor
final class CopyConfirmationPresenter {
  var confirm: (@MainActor (String) -> Void)?
}

extension NativeViewContext {
  var copyFileCitation: @MainActor (String) -> Void {
    let links = workspaceFileLinks
    let copy = copyWithConfirmation
    return { cited in
      copy.filePath(links?.copyPath(for: cited) ?? WorkspacePaths.citation(cited).path)
    }
  }

  /// Copies with a confirmation toast; copies silently outside a confirmation host.
  public var copyWithConfirmation: CopyAction {
    get { self[CopyWithConfirmationOption.self] }
    set { self[CopyWithConfirmationOption.self] = newValue }
  }

  private enum CopyWithConfirmationOption: NativeContextKey {
    static let defaultValue = CopyAction(presenter: nil)
  }
}

/// Hosts one copy confirmation overlay per window, preserving its timer across context updates.
public final class CopyConfirmationHost: NativeLayoutView {
  private let presenter = CopyConfirmationPresenter()
  private let banner = NativeValue<TransientBanner?>.local(nil)
  private let overlay: TransientBannerPresenter
  /// Child context whose copy action routes confirmations to this host.
  public private(set) var context: NativeViewContext

  /// Creates the confirmation host for a window.
  public init(in context: NativeViewContext) {
    self.context = context
    overlay = TransientBannerPresenter(content: nil, banner: banner, context: context)
    super.init(frame: .zero)
    presenter.confirm = { [weak self] message in
      guard let self else { return }
      let current = TransientBanner(message: message)
      banner.value = current
      overlay.display(current)
      #if os(iOS)
        UINotificationFeedbackGenerator(view: self).notificationOccurred(.success)
      #endif
    }
    update(context)
    addSubview(overlay)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  /// Refreshes window values while keeping the same copy confirmation presenter.
  public func update(_ context: NativeViewContext) {
    self.context = context
    self.context.copyWithConfirmation = CopyAction(presenter: presenter)
    overlay.context = self.context
  }

  /// Workspace content displayed beneath the confirmation toast.
  public var content: NativeView? {
    get { overlay.content }
    set { overlay.content = newValue }
  }

  public override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    overlay.preferredSize(in: limit)
  }
}

extension NativeViewContext {
  /// Wraps a root view in a window's copy-confirmation host.
  public func copyConfirmations(_ build: (NativeViewContext) -> NativeView) -> NativeView {
    let host = CopyConfirmationHost(in: self)
    host.content = build(host.context)
    return host
  }
}

struct ConfirmedCopyButton {
  let title: String
  let systemImage: String
  let text: String
  let confirmation: String

  func entry(in context: NativeViewContext) -> TabMenuEntry {
    .action(
      .init(title: title, symbol: systemImage) { [copy = context.copyWithConfirmation] in
        copy(text, confirmation: confirmation)
      })
  }
}
