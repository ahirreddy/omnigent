import Accessibility
public import Foundation
public import OmnigentPlatform
import QuartzCore

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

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
