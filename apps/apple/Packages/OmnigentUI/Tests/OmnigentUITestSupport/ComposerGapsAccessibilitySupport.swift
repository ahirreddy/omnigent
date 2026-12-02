#if os(macOS)
  import AppKit
  import OmnigentViewTesting

  /// SwiftUI's accessibility tree, which it builds once an assistive client says it's there. A
  /// process-local flag asks for it; nothing outside this process hears of it.
  extension OffscreenWindow {
    /// Runs `body` with the tree on, and turns it off again.
    func withAccessibilityTree<Result>(_ body: () throws -> Result) throws -> Result {
      let setter = NSSelectorFromString("accessibilitySetValue:forAttribute:")
      _ = unsafe NSApp.perform(setter, with: true, with: "AXEnhancedUserInterface")
      defer { _ = unsafe NSApp.perform(setter, with: false, with: "AXEnhancedUserInterface") }
      settle(0.2)
      return try body()
    }

    /// The accessibility element with this identifier.
    func accessibilityElement(_ identifier: String) throws -> NSObject {
      var pending: [Any] = [host]
      var seen = Set<ObjectIdentifier>()
      while let next = pending.popLast() {
        guard let element = next as? NSObject, seen.insert(ObjectIdentifier(element)).inserted
        else { continue }
        if Self.attribute("accessibilityIdentifier", of: element) as? String == identifier {
          return element
        }
        if let children = Self.attribute("accessibilityChildren", of: element) as? [Any] {
          pending.append(contentsOf: children)
        } else {
          // AppKit's table row and cell proxies expose children through the attribute API.
          let selector = NSSelectorFromString("accessibilityAttributeValue:")
          if element.responds(to: selector),
            let children = unsafe element.perform(selector, with: "AXChildren")?
              .takeUnretainedValue() as? [Any]
          {
            pending.append(contentsOf: children)
          }
        }
      }
      throw OffscreenWindowError.notFound(identifier)
    }

    /// Where the element with this identifier is, from the top left of the window's root view.
    func accessibilityFrame(_ identifier: String) throws -> CGRect {
      let element = try accessibilityElement(identifier)
      let frame = Self.attribute("accessibilityFrame", of: element) as? NSValue
      guard let onScreen = frame?.rectValue else {
        throw OffscreenWindowError.notFound("the frame of \(identifier)")
      }
      return host.convert(window.convertFromScreen(onScreen), from: nil)
    }

    /// Clicks the middle of the element with this identifier.
    func clickElement(_ identifier: String) throws {
      let frame = try withAccessibilityTree { try accessibilityFrame(identifier) }
      try click(CGPoint(x: frame.midX, y: frame.midY))
    }

    /// The custom action of this name on an element.
    func customAction(_ name: String, of element: NSObject) throws -> NSAccessibilityCustomAction {
      let actions = Self.attribute("accessibilityCustomActions", of: element)
      guard
        let action = (actions as? [NSAccessibilityCustomAction])?.first(where: { $0.name == name })
      else { throw OffscreenWindowError.notFound(name) }
      return action
    }

    private static func attribute(_ name: String, of element: NSObject) -> Any? {
      element.responds(to: NSSelectorFromString(name)) ? element.value(forKey: name) : nil
    }
  }
#endif
