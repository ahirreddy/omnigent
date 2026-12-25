#if DEBUG
  import AppKit

  // Bridges informal AX proxy objects (e.g. list cells) to NSAccessibilityProtocol for ChaosTargets.
  nonisolated final class ChaosLegacyElement: NSAccessibilityElement {
    private static let valueSelector = NSSelectorFromString("accessibilityAttributeValue:")
    private static let actionNamesSelector = NSSelectorFromString("accessibilityActionNames")
    private static let performSelector = NSSelectorFromString("accessibilityPerformAction:")
    private let object: NSObject

    static func element(_ item: Any) -> (any NSAccessibilityProtocol)? {
      if let element = item as? any NSAccessibilityProtocol { return element }
      guard let object = item as? NSObject,
        object.responds(to: valueSelector)
          || object.responds(to: NSSelectorFromString("accessibilityRole"))
      else { return nil }
      return ChaosLegacyElement(object)
    }
    private init(_ object: NSObject) {
      self.object = object
      super.init()
    }
    private func responds(_ name: String) -> Selector? {
      let selector = NSSelectorFromString(name)
      return object.responds(to: selector) ? selector : nil
    }
    private func value(_ method: String?, or attribute: String) -> Any? {
      if let method, let selector = responds(method) {
        return unsafe object.perform(selector)?.takeUnretainedValue()
      }
      guard object.responds(to: Self.valueSelector) else { return nil }
      return unsafe object.perform(Self.valueSelector, with: attribute)?.takeUnretainedValue()
    }
    private var actionNames: [String] {
      guard object.responds(to: Self.actionNamesSelector) else { return [] }
      return unsafe object.perform(Self.actionNamesSelector)?.takeUnretainedValue() as? [String]
        ?? []
    }
    private func perform(_ name: String) -> Bool {
      if let selector = responds("accessibilityPerform\(name)") {
        typealias Call = @convention(c) (NSObject, Selector) -> Bool
        return unsafe unsafeBitCast(object.method(for: selector), to: Call.self)(object, selector)
      }
      guard actionNames.contains("AX\(name)") else { return false }
      _ = unsafe object.perform(Self.performSelector, with: "AX\(name)")
      return true
    }
    var offersPress: Bool {
      responds("accessibilityPerformPress") != nil || actionNames.contains("AXPress")
    }
    override func accessibilityFrame() -> NSRect {
      if let selector = responds("accessibilityFrame") {
        typealias Call = @convention(c) (NSObject, Selector) -> NSRect
        return unsafe unsafeBitCast(object.method(for: selector), to: Call.self)(object, selector)
      }
      guard let position = (value(nil, or: "AXPosition") as? NSValue)?.pointValue,
        let size = (value(nil, or: "AXSize") as? NSValue)?.sizeValue
      else { return .zero }
      return NSRect(origin: position, size: size)
    }
    override func accessibilityParent() -> Any? { value("accessibilityParent", or: "AXParent") }
    override func isAccessibilityFocused() -> Bool { value(nil, or: "AXFocused") as? Bool ?? false }
    override func accessibilityIdentifier() -> String {
      value("accessibilityIdentifier", or: "AXIdentifier") as? String ?? ""
    }
    // swiftlint:disable:next discouraged_optional_collection
    override func accessibilityChildren() -> [Any]? {
      value("accessibilityChildren", or: "AXChildren") as? [Any]
    }
    override func accessibilityRole() -> NSAccessibility.Role? {
      (value("accessibilityRole", or: "AXRole") as? String).map {
        NSAccessibility.Role(rawValue: $0)
      }
    }
    override func accessibilityLabel() -> String? {
      value("accessibilityLabel", or: "AXDescription") as? String
        ?? value("accessibilityTitle", or: "AXTitle") as? String
    }
    override func accessibilityPerformPress() -> Bool { perform("Press") }
    override func accessibilityPerformIncrement() -> Bool { perform("Increment") }
    override func accessibilityPerformDecrement() -> Bool { perform("Decrement") }
  }
#endif
