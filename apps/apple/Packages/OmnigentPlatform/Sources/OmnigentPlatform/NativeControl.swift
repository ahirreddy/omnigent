#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Constraints proposed when measuring a native control (`nil` requests natural size).
public struct ControlSizeLimit: Hashable, Sendable {
  /// Proposed width in points, or `nil` for natural width.
  public var width: CGFloat?
  /// Proposed height in points, or `nil` for natural height.
  public var height: CGFloat?
  /// Proposes optional width and height limits.
  public init(width: CGFloat? = nil, height: CGFloat? = nil) {
    (self.width, self.height) = (width, height)
  }
  /// Proposes both dimensions of `size`.
  public init(_ size: CGSize) { self.init(width: size.width, height: size.height) }
}

/// Protocol for views that measure directly without triggering Auto Layout.
@MainActor
public protocol NativeMeasuring: AnyObject {
  /// Returns the preferred size fitting within `limit`.
  func preferredSize(in limit: ControlSizeLimit) -> CGSize
}

/// Target hosted inside ``BoundControl`` (either a view or a view controller).
@MainActor
public protocol NativeControlTarget: AnyObject {
  /// Platform view participating in layout.
  var controlView: NativeView { get }
}

extension NativeView: NativeControlTarget {
  /// The view itself.
  public var controlView: NativeView { self }
}

extension NativeViewController: NativeControlTarget {
  /// The controller's root view.
  public var controlView: NativeView { view }
}

/// Persistent coordinator and current view context passed to ``NativeControlConfiguration``.
@MainActor
public struct ControlContext<Coordinator> {
  /// Delegate retained across updates to the control.
  public let coordinator: Coordinator
  /// Window and pane traits for the current update.
  public var environment: NativeViewContext
  /// Pairs `coordinator` with `environment`.
  public init(coordinator: Coordinator, environment: NativeViewContext) {
    (self.coordinator, self.environment) = (coordinator, environment)
  }
}

/// Separates control creation from in-place updates of retained native controls.
@MainActor
public protocol NativeControlConfiguration {
  /// Hosted control or controller type.
  associatedtype Control: NativeControlTarget
  /// Persistent coordinator type.
  associatedtype Coordinator = Void
  /// Context type pairing ``Coordinator`` and ``NativeViewContext``.
  typealias Context = ControlContext<Coordinator>
  /// Creates the retained coordinator.
  func makeCoordinator() -> Coordinator
  /// Creates the underlying control once.
  func makeControl(context: Context) -> Control
  /// Updates `control` in place for the current configuration and context.
  func refresh(_ control: Control, context: Context)
  /// Optionally overrides measurement for `control` within `limit`.
  func measure(_ limit: ControlSizeLimit, control: Control, context: Context) -> CGSize?
  /// Releases resources when ``BoundControl`` is deallocated.
  static func releaseControl(_ control: Control, coordinator: Coordinator)
}

extension NativeControlConfiguration where Coordinator == Void {
  /// Default no-op coordinator factory when `Coordinator == Void`.
  public func makeCoordinator() {}
}

extension NativeControlConfiguration {
  /// Uses the control's default measurement behavior.
  public func measure(_ limit: ControlSizeLimit, control: Control, context: Context) -> CGSize? {
    nil
  }
  /// Default no-op teardown.
  public static func releaseControl(_ control: Control, coordinator: Coordinator) {}
  /// Creates a retained ``BoundControl`` hosting this configuration.
  public func makeView(in environment: NativeViewContext = .init()) -> BoundControl<Self> {
    BoundControl(self, in: environment)
  }
}

/// Hosts a retained native control and its coordinator, applying configurations in place.
@MainActor
public final class BoundControl<Configuration: NativeControlConfiguration>: NativeLayoutView {
  /// Platform control retained across configuration updates.
  public let control: Configuration.Control
  /// Current context and persistent coordinator.
  public private(set) var context: Configuration.Context
  /// Last configuration applied to ``control``.
  public private(set) var configuration: Configuration
  private var attached = false
  /// Creates the coordinator and control and applies initial configuration.
  public init(_ configuration: Configuration, in environment: NativeViewContext) {
    self.configuration = configuration
    context = ControlContext(coordinator: configuration.makeCoordinator(), environment: environment)
    control = configuration.makeControl(context: context)
    super.init(frame: .zero)
    addSubview(control.controlView)
    attachmentDidChange = { [weak self] _ in self?.syncController() }
    configuration.refresh(control, context: context)
  }
  isolated deinit { Configuration.releaseControl(control, coordinator: context.coordinator) }
  /// Reconfigures the retained control in place and invalidates measurement.
  public func apply(_ next: Configuration, in environment: NativeViewContext) {
    configuration = next
    context.environment = environment
    next.refresh(control, context: context)
    invalidateMeasurement()
  }
  public override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    if let size = configuration.measure(limit, control: control, context: context) { return size }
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
  public override func arrange(in rect: CGRect) { control.controlView.place(in: rect) }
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
  /// Nearest ancestor view controller in the responder chain when attached to a window.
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
