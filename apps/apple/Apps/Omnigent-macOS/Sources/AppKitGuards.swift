import AppKit
import OSLog
import ObjectiveC

struct AppKitGuard {
  let install: () -> Bool
  let missing: String
}

enum AppKitSwizzle {
  static func exchange(
    _ target: AnyClass, _ pairs: [(Selector, Selector)], installed: inout Bool
  ) -> Bool {
    guard !installed else { return true }
    var originals: [Method] = unsafe []
    var replacements: [Method] = unsafe []
    for (original, replacement) in pairs {
      guard let orig = unsafe class_getInstanceMethod(target, original),
        let repl = unsafe class_getInstanceMethod(target, replacement)
      else { return false }
      unsafe originals.append(orig)
      unsafe replacements.append(repl)
    }
    for index in unsafe originals.indices {
      unsafe method_exchangeImplementations(originals[index], replacements[index])
    }
    installed = true
    return true
  }
}

extension NSAlert {
  static func make(
    _ title: String, message: String, style: Style = .informational, buttons: [String] = []
  ) -> NSAlert {
    let alert = NSAlert()
    alert.alertStyle = style
    alert.messageText = title
    alert.informativeText = message
    for label in buttons { alert.addButton(withTitle: label) }
    return alert
  }
}

extension NSTextField {
  static func make(
    _ text: String = "", wrapping: Bool = false, font: NSFont? = nil, color: NSColor? = nil,
    align: NSTextAlignment? = nil, id: String? = nil
  ) -> NSTextField {
    let field =
      wrapping ? NSTextField(wrappingLabelWithString: text) : NSTextField(labelWithString: text)
    if let font { field.font = font }
    if let color { field.textColor = color }
    if let align { field.alignment = align }
    if let id { field.setAccessibilityIdentifier(id) }
    return field
  }
}

extension NSButton {
  static func make(
    _ title: String, target: AnyObject, action: Selector, key: String = "", id: String? = nil
  ) -> NSButton {
    let button = NSButton(title: title, target: target, action: action)
    if !key.isEmpty { button.keyEquivalent = key }
    if let id { button.setAccessibilityIdentifier(id) }
    return button
  }
}

extension NSProgressIndicator {
  static func smallSpinner(animating: Bool = false) -> NSProgressIndicator {
    let spinner = NSProgressIndicator()
    spinner.style = .spinning
    spinner.controlSize = .small
    if animating { spinner.startAnimation(nil) }
    return spinner
  }
}

extension OmnigentMacAppDelegate {
  static var appKitGuards: [AppKitGuard] {
    var guards = [
      AppKitGuard(
        install: MenuTitleGuard.install,
        missing: "AppKit lacks the menu item title setter; nil titles are unguarded."),
      AppKitGuard(
        install: TableRowGuard.install,
        missing: "AppKit lacks the table row methods; drags and menus on removed rows quit."),
      AppKitGuard(
        install: WindowsMenuGuard.install,
        missing: "AppKit lacks the Windows menu methods; arranging while a window changes quits."),
      AppKitGuard(
        install: SingleLinePasteGuard.install,
        missing: "AppKit lacks the text view paste method; pasted lines stay unjoined."),
    ]
    #if OMNIGENT_CHROMIUM
      guards.append(
        AppKitGuard(
          install: ScrollMonitorGuard.install,
          missing: "AppKit lacks the scroll monitor to guard; its resumes are unguarded."))
    #endif
    return guards
  }
  @discardableResult
  static func install(_ guards: [AppKitGuard], logger: Logger) -> [String] {
    let missing = guards.filter { !$0.install() }.map(\.missing)
    for message in missing { logger.error("\(message, privacy: .public)") }
    return missing
  }
}
