#if os(iOS)
  public import UIKit

  /// A failure to drive an in-process window.
  public enum InProcessWindowError: Error, Equatable, CustomStringConvertible {
    /// UIKit or the simulator's accessibility library declined what the window needs.
    case unavailable(String)
    /// No element has this identifier or label.
    case notFound(String)
    /// The element is disabled or declined activation.
    case notActivated(String)
    /// A sentence saying what failed.
    public var description: String {
      switch self {
      case .unavailable(let what): "Not available in this process: \(what)."
      case .notFound(let name): "Nothing is named \(name)."
      case .notActivated(let name): "\(name) is disabled or took no activation."
      }
    }
  }
  /// Hosts a UIKit view in a window and drives controls via accessibility activation.
  @MainActor public final class InProcessWindow {
    /// The window holding the view.
    public let window: UIWindow
    /// The controller whose view fills the window.
    public let controller: UIViewController
    /// Puts a controller's view on a key window and lays it out.
    public init(
      controller: UIViewController, width: CGFloat = 393, height: CGFloat = 852,
      horizontalSizeClass: UIUserInterfaceSizeClass = .compact, style: UIUserInterfaceStyle = .dark
    ) throws {
      try AccessibilityAutomation.enable()
      guard let window = (UIWindow.self as NSObject.Type).init() as? UIWindow else {
        throw InProcessWindowError.unavailable("a window")
      }
      (self.window, self.controller) = (window, controller)
      window.frame = CGRect(x: 0, y: 0, width: width, height: height)
      window.traitOverrides.horizontalSizeClass = horizontalSizeClass
      (window.traitOverrides.userInterfaceStyle, window.rootViewController) = (style, controller)
      _ = (window.makeKeyAndVisible(), window.layoutIfNeeded())
    }
    /// Hosts a UIKit view, filling the window.
    public convenience init(
      view: UIView, width: CGFloat = 393, height: CGFloat = 852,
      horizontalSizeClass: UIUserInterfaceSizeClass = .compact
    ) throws {
      let controller = UIViewController()
      try self.init(
        controller: controller, width: width, height: height,
        horizontalSizeClass: horizontalSizeClass)
      view.frame = controller.view.bounds
      view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      _ = (controller.view.addSubview(view), window.layoutIfNeeded())
    }
    /// Takes the view off the screen. Later activations find nothing.
    public func close() { (window.isHidden, window.rootViewController) = (true, nil) }
    /// Lets the main run loop turn so state changes, tasks and layout proceed.
    public func settle(_ duration: Duration = .milliseconds(60)) async {
      window.layoutIfNeeded()
      let nanos =
        duration.components.seconds * 1_000_000_000 + duration.components.attoseconds
        / 1_000_000_000
      await withCheckedContinuation { continuation in
        DispatchQueue.main.asyncAfter(deadline: .now() + .nanoseconds(Int(nanos))) {
          continuation.resume()
        }
      }
      window.layoutIfNeeded()
    }
    /// Visible views and their accessibility elements, in depth-first order.
    public var elements: [NSObject] { Self.elements(under: window, depth: 0) }
    /// The accessibility identifiers on screen, in depth-first order.
    public var identifiers: [String] { elements.compactMap(Self.identifier(of:)) }
    /// The non-empty accessibility labels on screen, in depth-first order.
    public var labels: [String] { elements.compactMap(Self.label(of:)).filter { !$0.isEmpty } }
    private static func elements(under root: NSObject, depth: Int) -> [NSObject] {
      guard depth < 60, (root as? UIView)?.isHidden != true else { return [] }
      guard !root.accessibilityElementsHidden else { return [root] }
      let children =
        (root.accessibilityElements as? [NSObject]) ?? (root as? UIView)?.subviews ?? []
      return [root] + children.flatMap { elements(under: $0, depth: depth + 1) }
    }
    private static func identifier(of element: NSObject) -> String? {
      let key = "accessibilityIdentifier"
      guard element.responds(to: NSSelectorFromString(key)) else { return nil }
      return element.value(forKey: key) as? String
    }
    private static func label(of element: NSObject) -> String? {
      element.accessibilityLabel ?? (element as? UILabel)?.text
        ?? (element as? UIButton)?.currentTitle
    }
    private func firstElement(named name: String) -> NSObject? {
      let all = elements
      return all.first { Self.identifier(of: $0) == name }
        ?? all.first { Self.label(of: $0) == name }
    }
    /// The first element in depth-first order with this accessibility identifier or label.
    public func element(_ name: String) throws -> NSObject {
      guard let found = firstElement(named: name) else { throw InProcessWindowError.notFound(name) }
      return found
    }
    /// Whether an element with this identifier or label is on screen.
    public func shows(_ name: String) -> Bool { firstElement(named: name) != nil }
    /// Whether the element takes activation.
    public func isEnabled(_ name: String) throws -> Bool { Self.enabled(try element(name)) }
    private static func enabled(_ element: NSObject) -> Bool {
      (element as? UIControl)?.isEnabled != false
        && !element.accessibilityTraits.contains(.notEnabled)
    }
    /// The element's accessibility value.
    public func value(of name: String) throws -> String? {
      let target = try element(name)
      if let explicit = target.accessibilityValue { return explicit }
      if let toggle = target as? UISwitch { return toggle.isOn ? "1" : "0" }
      return (target as? UIProgressView).map { "\(Int(($0.progress * 100).rounded()))%" }
    }
    /// Presses a control via accessibility activation, then settles.
    public func activate(_ name: String) async throws {
      let target = try element(name)
      guard Self.enabled(target), target.accessibilityActivate() || Self.press(target) else {
        throw InProcessWindowError.notActivated(name)
      }
      await settle()
    }
    private static func press(_ element: NSObject) -> Bool {
      guard let control = element as? UIControl else { return false }
      if let toggle = control as? UISwitch {
        _ = (toggle.setOn(!toggle.isOn, animated: false), toggle.sendActions(for: .valueChanged))
        return true
      }
      for event in [UIControl.Event.primaryActionTriggered, .touchUpInside]
      where control.allControlEvents.contains(event) {
        control.sendActions(for: event)
        return true
      }
      return false
    }
    /// The views of one type under the window, in depth-first order.
    public func views<Found: UIView>(_ type: Found.Type) -> [Found] {
      var (found, pending): ([Found], [UIView]) = ([], [window])
      while let view = pending.popLast() {
        if let match = view as? Found { found.append(match) }
        pending.append(contentsOf: view.subviews.reversed())
      }
      return found
    }
  }
  enum AccessibilityAutomation {
    private typealias Setter = @convention(c) (Int32) -> Void
    static func enable(library path: String = "/usr/lib/libAccessibility.dylib") throws {
      guard let library = unsafe dlopen(path, RTLD_NOW) else {
        throw InProcessWindowError.unavailable("the accessibility library at \(path)")
      }
      guard let symbol = unsafe dlsym(library, "_AXSSetAutomationEnabled") else {
        throw InProcessWindowError.unavailable("the accessibility automation switch")
      }
      unsafe unsafeBitCast(symbol, to: Setter.self)(1)
    }
  }
#endif
