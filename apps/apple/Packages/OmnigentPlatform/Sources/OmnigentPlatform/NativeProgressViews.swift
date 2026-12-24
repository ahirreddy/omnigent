public import Foundation

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Visual size variant for ``NativeSpinner``.
public nonisolated enum NativeSpinnerSize: Equatable, Sendable {
  case mini
  case small
  case regular
}

/// Cross-platform indeterminate activity spinner that pauses animation while detached from a
/// window.
@MainActor
public final class NativeSpinner: NativeLayoutView {
  #if os(macOS)
    private let indicator = NSProgressIndicator()
  #else
    private let indicator: UIActivityIndicatorView
  #endif

  /// Fixed visual size of the spinner.
  public let spinnerSize: NativeSpinnerSize
  /// Whether the spinner should animate when attached to a window.
  public var isSpinning: Bool { didSet { if isSpinning != oldValue { syncAnimation() } } }

  /// Creates an indeterminate spinning indicator.
  public init(size: NativeSpinnerSize = .small, spinning: Bool = true) {
    spinnerSize = size
    isSpinning = spinning
    #if os(iOS)
      indicator = UIActivityIndicatorView(style: size == .regular ? .large : .medium)
    #endif
    super.init(frame: .zero)
    #if os(macOS)
      indicator.style = .spinning
      indicator.controlSize = size == .mini ? .mini : (size == .small ? .small : .regular)
      indicator.isDisplayedWhenStopped = false
      indicator.sizeToFit()
    #else
      indicator.hidesWhenStopped = true
      if size == .mini { indicator.transform = CGAffineTransform(scaleX: 0.75, y: 0.75) }
    #endif
    addSubview(indicator)
    attachmentDidChange = { [weak self] _ in self?.syncAnimation() }
    syncAnimation()
  }

  private var preferredDimension: CGFloat {
    let raw = indicator.intrinsicContentSize.width
    #if os(macOS)
      if raw > 0 && raw.isFinite { return ceil(raw) }
      return spinnerSize == .mini ? 12 : (spinnerSize == .small ? 16 : 32)
    #else
      let base = raw > 0 && raw.isFinite ? raw : (spinnerSize == .regular ? 37 : 20)
      return ceil(spinnerSize == .mini ? base * 0.75 : base)
    #endif
  }

  public override var intrinsicContentSize: CGSize {
    CGSize(width: preferredDimension, height: preferredDimension)
  }

  public override func preferredSize(in limit: ControlSizeLimit) -> CGSize { intrinsicContentSize }

  public override func arrange(in rect: CGRect) {
    let side = min(preferredDimension, min(rect.width, rect.height))
    #if os(macOS)
      indicator.place(
        in: CGRect(x: rect.midX - side / 2, y: rect.midY - side / 2, width: side, height: side))
    #else
      indicator.center = CGPoint(x: rect.midX, y: rect.midY)
      if spinnerSize != .mini {
        indicator.bounds = CGRect(origin: .zero, size: CGSize(width: side, height: side))
      }
    #endif
  }

  private func syncAnimation() {
    let shouldAnimate = isSpinning && isAttachedToWindow
    indicator.isHidden = !isSpinning
    #if os(macOS)
      if shouldAnimate { indicator.startAnimation(nil) } else { indicator.stopAnimation(nil) }
    #else
      if shouldAnimate { indicator.startAnimating() } else { indicator.stopAnimating() }
    #endif
  }
}

/// A centered progress indicator with a caption that stays visible at narrow widths.
@MainActor
public final class LoadingCaptionView: NativeLayoutView {
  private let spinner = NativeSpinner(size: .small)
  private let label = NativeLabel(font: .preferredFont(forTextStyle: .body), secondary: true)
  private let stack: NativeStack

  /// Text announced for the progress indicator.
  public var title: String {
    didSet {
      guard oldValue != title else { return }
      applyTitle()
    }
  }

  /// Shows progress while the pane waits for content.
  public init(title: String) {
    self.title = title
    stack = NativeStack(.vertical, spacing: 8, alignment: .center, views: [spinner, label])
    super.init(frame: .zero)
    label.align(.center)
    label.configureAccessibility(isElement: false)
    spinner.configureAccessibility(isElement: true)
    addSubview(stack)
    applyTitle()
  }

  public override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    stack.preferredSize(in: limit)
  }

  public override func arrange(in rect: CGRect) {
    let size = stack.preferredSize(in: .init(width: rect.width))
    let height = min(rect.height, size.height)
    stack.place(
      x: rect.minX, y: floor(rect.minY + (rect.height - height) / 2), width: rect.width,
      height: height)
  }

  private func applyTitle() {
    label.value = title
    spinner.configureAccessibility(label: title)
    invalidateMeasurement()
  }
}

/// Keeps an attached pane's last frame unobstructed during a brief reconnect.
@MainActor
public final class HostReconnectView: NativeLayoutView {
  /// Immediately retries the pane's current connection.
  public var retry: @MainActor () -> Void
  private var delay: Task<Void, Never>?
  private let capsule: NativeBlurSurface

  /// Shows a retry immediately on first connection and after a grace period on reconnect.
  public init(wasAttached: Bool, retry: @escaping @MainActor () -> Void) {
    self.retry = retry
    let spinner = NativeSpinner(size: .small)
    let label = NativeLabel(
      "Reconnecting to the host…", font: .preferredFont(forTextStyle: .callout))
    let button = NativeButton("Retry")
    let content = NativeStack(
      .horizontal, spacing: 8, insets: .init(top: 8, leading: 12, bottom: 8, trailing: 10),
      alignment: .center)
    content.append(spinner)
    content.append(label, share: 1)
    content.append(button)
    capsule = NativeBlurSurface(style: .popover, cornerRadius: 18, content: content)
    super.init(frame: .zero)
    hitTestBehavior = .passThroughBackground
    button.onPress = { [weak self] in self?.retry() }
    addSubview(capsule)
    if wasAttached {
      capsule.isHidden = true
      delay = Task { [weak self] in
        do { try await Task.sleep(for: HostReconnectNotice.gracePeriod) } catch { return }
        self?.capsule.isHidden = false
      }
    }
  }

  deinit { delay?.cancel() }

  public override func arrange(in rect: CGRect) {
    let maxWidth = max(0, rect.width)
    let size = capsule.contentSizeThatFits(width: maxWidth)
    let width = min(maxWidth, size.width)
    let height = max(40, size.height)
    capsule.place(
      x: floor(rect.minX + (rect.width - width) / 2),
      y: floor(rect.minY + (rect.height - height) / 2), width: width, height: height)
  }
}
