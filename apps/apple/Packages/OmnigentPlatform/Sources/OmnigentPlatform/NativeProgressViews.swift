public import Foundation

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Visual size variant for ``NativeSpinner``.
public nonisolated enum NativeSpinnerSize: Equatable, Sendable {
  case mini
  case small
  case regular
}

/// Cross-platform indeterminate activity spinner that pauses animation while detached from a window.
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

  #if os(macOS)
    public override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      syncAnimation()
    }
  #else
    public override func didMoveToWindow() {
      super.didMoveToWindow()
      syncAnimation()
    }
  #endif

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
public final class LoadingCaptionView: NativeView {
  #if os(macOS)
    private let spinner = NSProgressIndicator()
    private let label = NSTextField(wrappingLabelWithString: "")
  #else
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let label = UILabel()
  #endif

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
    super.init(frame: .zero)
    #if os(macOS)
      spinner.style = .spinning
      spinner.controlSize = .small
      spinner.startAnimation(nil)
      label.textColor = .secondaryLabelColor
      label.alignment = .center
      label.setAccessibilityElement(false)
    #else
      spinner.isAccessibilityElement = true
      spinner.startAnimating()
      label.isAccessibilityElement = false
      label.font = .preferredFont(forTextStyle: .body)
      label.adjustsFontForContentSizeCategory = true
      label.numberOfLines = 0
      label.textAlignment = .center
      label.textColor = .secondaryLabel
    #endif
    applyTitle()
    for child in [spinner, label] as [NativeView] {
      child.translatesAutoresizingMaskIntoConstraints = false
      addSubview(child)
    }
    let content = NativeLayoutGuide()
    addLayoutGuide(content)
    NSLayoutConstraint.activate([
      content.centerYAnchor.constraint(equalTo: centerYAnchor),
      spinner.topAnchor.constraint(equalTo: content.topAnchor),
      spinner.centerXAnchor.constraint(equalTo: centerXAnchor),
      label.centerXAnchor.constraint(equalTo: centerXAnchor),
      label.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor),
      label.topAnchor.constraint(equalTo: spinner.bottomAnchor, constant: 8),
      label.bottomAnchor.constraint(equalTo: content.bottomAnchor),
      content.leadingAnchor.constraint(equalTo: leadingAnchor),
      content.widthAnchor.constraint(equalTo: widthAnchor),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  /// Space required by the spinner and a single line of text.
  public override var intrinsicContentSize: CGSize {
    let icon = spinner.intrinsicContentSize
    let caption = label.intrinsicContentSize
    return CGSize(width: max(icon.width, caption.width), height: icon.height + 8 + caption.height)
  }

  private func applyTitle() {
    #if os(macOS)
      label.stringValue = title
      spinner.setAccessibilityLabel(title)
    #else
      label.text = title
      spinner.accessibilityLabel = title
    #endif
    invalidateIntrinsicContentSize()
  }
}

#if os(macOS)
  private typealias NativeLayoutGuide = NSLayoutGuide
#else
  private typealias NativeLayoutGuide = UILayoutGuide
#endif

/// Keeps an attached pane's last frame unobstructed during a brief reconnect.
@MainActor
public final class HostReconnectView: NativeView {
  /// Immediately retries the pane's current connection.
  public var retry: @MainActor () -> Void
  private var delay: Task<Void, Never>?
  #if os(macOS)
    private let capsule = NSVisualEffectView()
    private let spinner = NSProgressIndicator()
    private let button = NSButton(title: "Retry", target: nil, action: nil)
    private let label = NSTextField(wrappingLabelWithString: "Reconnecting to the host…")
  #else
    private let capsule = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let button = UIButton(type: .system)
    private let label = UILabel()
  #endif

  /// Shows a retry immediately on first connection and after a grace period on reconnect.
  public init(wasAttached: Bool, retry: @escaping @MainActor () -> Void) {
    self.retry = retry
    super.init(frame: .zero)
    installCapsule()
    if wasAttached {
      capsule.isHidden = true
      delay = Task { [weak self] in
        do { try await Task.sleep(for: HostReconnectNotice.gracePeriod) } catch { return }
        self?.capsule.isHidden = false
      }
    }
  }

  private func installCapsule() {
    #if os(macOS)
      capsule.material = .popover
      capsule.blendingMode = .withinWindow
      capsule.wantsLayer = true
      capsule.layer?.cornerRadius = 18
      spinner.style = .spinning
      spinner.controlSize = .small
      spinner.startAnimation(nil)
      label.font = .preferredFont(forTextStyle: .callout)
      button.target = self
      button.action = #selector(retryNow)
      let content = capsule
    #else
      capsule.layer.cornerRadius = 18
      capsule.clipsToBounds = true
      spinner.startAnimating()
      label.text = "Reconnecting to the host…"
      label.font = .preferredFont(forTextStyle: .callout)
      label.adjustsFontForContentSizeCategory = true
      label.numberOfLines = 0
      button.configuration = .tinted()
      button.setTitle("Retry", for: .normal)
      button.addTarget(self, action: #selector(retryNow), for: .touchUpInside)
      let content = capsule.contentView
    #endif
    addSubview(capsule)
    capsule.translatesAutoresizingMaskIntoConstraints = false
    for child in [spinner, label, button] as [NativeView] {
      child.translatesAutoresizingMaskIntoConstraints = false
      content.addSubview(child)
    }
    button.setContentCompressionResistancePriority(.required, for: .horizontal)
    let width = capsule.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor)
    width.priority = .init(999)
    let height = capsule.heightAnchor.constraint(equalToConstant: 40)
    height.priority = .defaultLow
    NSLayoutConstraint.activate([
      capsule.centerXAnchor.constraint(equalTo: centerXAnchor),
      capsule.centerYAnchor.constraint(equalTo: centerYAnchor), width, height,
      spinner.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
      spinner.centerYAnchor.constraint(equalTo: content.centerYAnchor),
      label.leadingAnchor.constraint(equalTo: spinner.trailingAnchor, constant: 8),
      label.centerYAnchor.constraint(equalTo: content.centerYAnchor),
      label.topAnchor.constraint(greaterThanOrEqualTo: content.topAnchor, constant: 8),
      button.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 8),
      button.topAnchor.constraint(greaterThanOrEqualTo: content.topAnchor, constant: 8),
      button.centerYAnchor.constraint(equalTo: content.centerYAnchor),
      button.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -10),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  deinit { delay?.cancel() }

  @objc private func retryNow() { retry() }

  #if os(macOS)
    /// The underlying pane handles events outside the notice.
    public override func hitTest(_ point: NSPoint) -> NSView? {
      let hit = super.hitTest(point)
      return hit === self ? nil : hit
    }
  #else
    /// The underlying pane handles events outside the notice.
    public override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
      let hit = super.hitTest(point, with: event)
      return hit === self ? nil : hit
    }
  #endif
}
