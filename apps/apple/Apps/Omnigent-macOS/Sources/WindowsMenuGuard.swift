import AppKit

// Defers Windows menu mutations triggered while arrangeInFront: iterates the menu entries.
enum WindowsMenuGuard {
  private static var isInstalled = false
  nonisolated(unsafe) private static var isArranging = false
  nonisolated(unsafe) private static var held: [() -> Void] = []
  nonisolated static let alternateArrangeSelector = NSSelectorFromString(
    "alternateArrangeInFront:")

  @MainActor @discardableResult
  static func install() -> Bool {
    AppKitSwizzle.exchange(
      NSApplication.self,
      [
        (
          #selector(NSApplication.arrangeInFront(_:)),
          #selector(NSApplication.windowsMenuGuardArrange(_:))
        ),
        (alternateArrangeSelector, #selector(NSApplication.windowsMenuGuardAlternateArrange(_:))),
        (
          #selector(NSApplication.changeWindowsItem(_:title:filename:)),
          #selector(NSApplication.windowsMenuGuardChange(_:title:filename:))
        ),
        (
          #selector(NSApplication.addWindowsItem(_:title:filename:)),
          #selector(NSApplication.windowsMenuGuardAdd(_:title:filename:))
        ),
        (
          #selector(NSApplication.removeWindowsItem(_:)),
          #selector(NSApplication.windowsMenuGuardRemove(_:))
        ),
      ],
      installed: &isInstalled)
  }
  nonisolated static func holdingChanges(_ arrange: () -> Void) {
    guard unsafe !isArranging else {
      arrange()
      return
    }
    unsafe isArranging = true
    arrange()
    unsafe isArranging = false
    let changes = unsafe held
    unsafe held = []
    for change in changes { change() }
  }
  nonisolated static func deferOrRun(_ action: @escaping () -> Void) {
    if unsafe isArranging { unsafe held.append(action) } else { action() }
  }
}

extension NSApplication {
  @objc nonisolated fileprivate func windowsMenuGuardArrange(_ sender: Any?) {
    WindowsMenuGuard.holdingChanges { windowsMenuGuardArrange(sender) }
  }
  @objc nonisolated fileprivate func windowsMenuGuardAlternateArrange(_ sender: Any?) {
    WindowsMenuGuard.holdingChanges { windowsMenuGuardAlternateArrange(sender) }
  }
  @objc nonisolated fileprivate func windowsMenuGuardChange(
    _ window: NSWindow?, title: String?, filename: Bool
  ) {
    WindowsMenuGuard.deferOrRun {
      self.windowsMenuGuardChange(window, title: title, filename: filename)
    }
  }
  @objc nonisolated fileprivate func windowsMenuGuardAdd(
    _ window: NSWindow?, title: String?, filename: Bool
  ) {
    WindowsMenuGuard.deferOrRun {
      self.windowsMenuGuardAdd(window, title: title, filename: filename)
    }
  }
  @objc nonisolated fileprivate func windowsMenuGuardRemove(_ window: NSWindow?) {
    WindowsMenuGuard.deferOrRun { self.windowsMenuGuardRemove(window) }
  }
}
