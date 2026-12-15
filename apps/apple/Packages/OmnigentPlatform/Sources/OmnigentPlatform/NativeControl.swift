#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Constraints passed to the measurement of a native control. Nil requests its ideal size.
public struct ControlSizeLimit: Hashable, Sendable {
  /// The proposed width in points, or nil for the natural width.
  public var width: CGFloat?
  /// The proposed height in points, or nil for the natural height.
  public var height: CGFloat?

  /// Propose one or both dimensions to the control.
  public init(width: CGFloat? = nil, height: CGFloat? = nil) {
    self.width = width
    self.height = height
  }

  /// Propose both dimensions of an existing size.
  public init(_ size: CGSize) { self.init(width: size.width, height: size.height) }
}

/// Views can measure directly without recursively asking Auto Layout to lay them out.
@MainActor
public protocol NativeMeasuring: AnyObject {
  func preferredSize(in limit: ControlSizeLimit) -> CGSize
}

/// A control can own either a view or a controller embedded in the nearest parent controller.
@MainActor
public protocol NativeControlTarget: AnyObject {
  var controlView: NativeView { get }
}

extension NativeView: NativeControlTarget {
  /// A view can be embedded directly.
  public var controlView: NativeView { self }
}

extension NativeViewController: NativeControlTarget {
  /// The controller owns the view that participates in layout.
  public var controlView: NativeView { view }
}

/// The delegate and window inputs needed to configure an existing control.
@MainActor
public struct ControlContext<Coordinator> {
  /// The delegate shared by all updates to this control.
  public let coordinator: Coordinator
  /// The window and pane state for this update.
  public var environment: NativeViewContext
  /// Pair the retained coordinator with its current environment.
  public init(coordinator: Coordinator, environment: NativeViewContext) {
    self.coordinator = coordinator
    self.environment = environment
  }
}

/// Separates control creation from refreshing retained tables, editors and other stateful views.
@MainActor
public protocol NativeControlConfiguration {
  associatedtype Control: NativeControlTarget
  associatedtype Coordinator = Void
  typealias Context = ControlContext<Coordinator>

  func makeCoordinator() -> Coordinator
  func makeControl(context: Context) -> Control
  func refresh(_ control: Control, context: Context)
  func measure(_ limit: ControlSizeLimit, control: Control, context: Context) -> CGSize?
  static func releaseControl(_ control: Control, coordinator: Coordinator)
}

extension NativeControlConfiguration where Coordinator == Void {
  /// No delegate is needed when the coordinator is Void.
  public func makeCoordinator() {}
}

extension NativeControlConfiguration {
  /// Use the control’s own sizing behavior by default.
  public func measure(_ limit: ControlSizeLimit, control: Control, context: Context) -> CGSize? {
    nil
  }

  /// Controls without external observers need no explicit teardown.
  public static func releaseControl(_ control: Control, coordinator: Coordinator) {}

  /// Builds a retained control that can be reconfigured without changing its identity.
  public func makeView(in environment: NativeViewContext = .init()) -> BoundControl<Self> {
    BoundControl(self, in: environment)
  }
}

/// Owns a native view's delegate and applies its configuration in place.
@MainActor
public final class BoundControl<Configuration: NativeControlConfiguration>: NativeView,
  NativeMeasuring
{
  /// The platform control retained across configuration changes.
  public let control: Configuration.Control
  /// The current inputs and persistent delegate.
  public private(set) var context: Configuration.Context
  /// The configuration last applied to the platform control.
  public private(set) var configuration: Configuration
  private var attached = false

  /// Create the delegate and control and apply their initial state.
  public init(_ configuration: Configuration, in environment: NativeViewContext) {
    self.configuration = configuration
    context = ControlContext(
      coordinator: configuration.makeCoordinator(), environment: environment)
    control = configuration.makeControl(context: context)
    super.init(frame: .zero)
    let content = control.controlView
    #if os(macOS)
      setAccessibilityElement(false)
    #endif
    addSubview(content)
    configuration.refresh(control, context: context)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  isolated deinit {
    Configuration.releaseControl(control, coordinator: context.coordinator)
  }

  /// Reuses the same control and delegate, preserving focus, selection and scroll position.
  public func apply(_ next: Configuration, in environment: NativeViewContext) {
    configuration = next
    context.environment = environment
    next.refresh(control, context: context)
    invalidateIntrinsicContentSize()
  }

  /// Prefer the configured measurement, then the control’s own size.
  public func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    if let size = configuration.measure(limit, control: control, context: context) {
      return size
    }
    let content = control.controlView
    if let direct = content as? any NativeMeasuring { return direct.preferredSize(in: limit) }
    let intrinsic = content.intrinsicContentSize
    return CGSize(
      width: limit.width ?? max(0, intrinsic.width),
      height: limit.height ?? max(0, intrinsic.height))
  }

  public override var intrinsicContentSize: CGSize {
    let limit = ControlSizeLimit(width: bounds.width > 0 ? bounds.width : nil)
    return configuration.measure(limit, control: control, context: context)
      ?? control.controlView.intrinsicContentSize
  }

  private func layoutControl() {
    if control.controlView.frame != bounds { control.controlView.frame = bounds }
  }

  #if os(macOS)
    public override var isFlipped: Bool { true }
    public override func layout() {
      super.layout()
      layoutControl()
    }
    public override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      syncController()
    }
  #else
    public override func layoutSubviews() {
      super.layoutSubviews()
      layoutControl()
    }
    public override func sizeThatFits(_ size: CGSize) -> CGSize { preferredSize(in: .init(size)) }
    public override func didMoveToWindow() {
      super.didMoveToWindow()
      syncController()
    }
  #endif

  private func syncController() {
    guard let child = control as? NativeViewController else { return }
    let owner = containingController
    if attached && child.parent !== owner {
      #if os(iOS)
        child.willMove(toParent: nil)
      #endif
      child.removeFromParent()
      attached = false
    }
    guard !attached, let owner, owner !== child, child.parent == nil else { return }
    owner.addChild(child)
    #if os(iOS)
      child.didMove(toParent: owner)
    #endif
    attached = true
  }
}

extension NativeView {
  /// Finds the actual parent controller for this window, including sheets and additional scenes.
  public var containingController: NativeViewController? {
    #if os(macOS)
      guard unsafe window != nil else { return nil }
      var responder = unsafe nextResponder
      while let next = responder {
        if let controller = next as? NSViewController { return controller }
        responder = unsafe next.nextResponder
      }
    #else
      guard window != nil else { return nil }
      var responder = next
      while let current = responder {
        if let controller = current as? UIViewController { return controller }
        responder = current.next
      }
    #endif
    return nil
  }
}
