import Accessibility
public import Foundation
public import OmnigentPlatform
import QuartzCore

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

/// A short confirmation that hides itself (the web's toasts): "Reply sent to Fix tests",
/// optionally with one action such as Open.
nonisolated public struct TransientBanner: Hashable, Sendable, Identifiable {
  /// Distinguishes repeats of the same message, so each one restarts the timer.
  public var id = UUID()
  /// What happened.
  public var message: String
  /// The action's title, when it has one.
  public var actionTitle: String?

  /// A status update can override the presenter’s default icon and wait for completion.
  public var symbol: String?
  /// Keeps the banner visible until its owner clears it or the user dismisses it.
  public var persists = false

  /// Creates a banner.
  public init(message: String, actionTitle: String? = nil) {
    self.message = message
    self.actionTitle = actionTitle
  }
}

extension NativeView {
  /// Overlays a confirmation. Only its own action and dismiss controls take input.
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

/// The timer belongs to one visible message. Replacing that message restarts the full interval.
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
        observation.bind {
          banner.value
        } update: { [weak self] in
          self?.display($0)
        }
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
      in: CGRect(
        x: rect.midX - width / 2, y: max(0, rect.maxY - margin - height),
        width: width, height: height))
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
      insets: .init(horizontal: Theme.Spacing.large, vertical: Theme.Spacing.small))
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
      let dismiss: @MainActor () -> Void = { [weak self] in self?.hide(current) }
      let close = ContentAction(
        "Dismiss", symbol: "xmark", iconOnly: true, in: context, action: dismiss)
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

/// Copies text and confirms it, as the web's toasts do ("Link copied"): a short banner, and a
/// haptic on touch. Outside a confirmation host it only copies. It holds no
/// closure, so it stays equal across updates.
public struct CopyAction: Equatable {
  let presenter: CopyConfirmationPresenter?

  /// Copies `text` and shows `confirmation`.
  /// - Parameters:
  ///   - text: What to copy.
  ///   - confirmation: For example "Link copied".
  @MainActor public func callAsFunction(_ text: String, confirmation: String) {
    Pasteboard.copy(text)
    presenter?.confirm?(confirmation)
  }

  /// A file citation may be copied before its location has been verified.
  func filePath(_ text: String) {
    let accepted = Pasteboard.write(text)
    presenter?.confirm?(accepted ? "Copied path" : "Couldn't copy the path")
  }

  /// Equal for the same window's presenter.
  public static func == (lhs: Self, rhs: Self) -> Bool { lhs.presenter === rhs.presenter }
}

/// Shows a window's copy confirmations; the host refreshes ``confirm`` on each update.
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

  /// Copies with a confirmation; only copies outside a confirmation host.
  public var copyWithConfirmation: CopyAction {
    get { self[CopyWithConfirmationOption.self] }
    set { self[CopyWithConfirmationOption.self] = newValue }
  }

  private enum CopyWithConfirmationOption: NativeContextKey {
    static let defaultValue = CopyAction(presenter: nil)
  }
}

/// One confirmation overlay and presenter per window. Updating the context preserves the timer.
public final class CopyConfirmationHost: NativeLayoutView {
  private let presenter = CopyConfirmationPresenter()
  private let banner = NativeValue<TransientBanner?>.local(nil)
  private let overlay: TransientBannerPresenter
  /// The child context whose copy action displays this host's confirmation banner.
  public private(set) var context: NativeViewContext

  /// Create this before building the workspace and pass its context to the content.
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

  /// Refreshes the window values and keeps the same copy action.
  public func update(_ context: NativeViewContext) {
    self.context = context
    self.context.copyWithConfirmation = CopyAction(presenter: presenter)
    overlay.context = self.context
  }

  /// The workspace, kept below the transient banner.
  public var content: NativeView? {
    get { overlay.content }
    set { overlay.content = newValue }
  }

  public override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    overlay.preferredSize(in: limit)
  }
}

extension NativeViewContext {
  /// Wraps a fixed root in a window's copy-confirmation host.
  public func copyConfirmations(_ build: (NativeViewContext) -> NativeView) -> NativeView {
    let host = CopyConfirmationHost(in: self)
    host.content = build(host.context)
    return host
  }
}

/// A copy action shared by menus and context menus.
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

/// A local confirmation restores the previous title and symbol after the last click.
struct CopyButton {
  let text: String
  var label = "Copy"
  var showsLabel = false
  var confirmationDuration: Duration = .seconds(2)

  func makeView(in context: NativeViewContext) -> ContentAction {
    let button = ContentAction(
      label, symbol: "doc.on.doc", iconOnly: !showsLabel, in: context
    ) {}
    let copy = context.copyWithConfirmation
    var restore: Task<Void, Never>?
    button.invoke = { [weak button] in
      guard let button else { return }
      copy(text, confirmation: "Copied")
      show(true, on: button)
      restore?.cancel()
      restore = Task { [weak button] in
        do { try await Task.sleep(for: Theme.Timing.pause(confirmationDuration)) } catch { return }
        if let button { show(false, on: button) }
      }
    }
    return button
  }

  private func show(_ copied: Bool, on button: ContentAction) {
    let title = copied ? "Copied" : label
    let symbol = copied ? "checkmark" : "doc.on.doc"
    #if os(macOS)
      button.setAccessibilityLabel(title)
      if showsLabel { button.title = title } else { button.toolTip = title }
      button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    #else
      button.accessibilityLabel = title
      if showsLabel { button.configuration?.title = title }
      button.configuration?.image = UIImage(systemName: symbol)
    #endif
    (button.contentParent as? NativeLayoutView)?.invalidateMeasurement()
  }
}
