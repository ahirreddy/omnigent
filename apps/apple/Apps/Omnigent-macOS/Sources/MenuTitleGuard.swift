import AppKit

// Guards toolbar overflow menus where AppKit passes nil to setTitle: and throws.
enum MenuTitleGuard {
  private static var isInstalled = false

  @MainActor @discardableResult
  static func install() -> Bool {
    AppKitSwizzle.exchange(
      NSMenuItem.self,
      [(#selector(setter: NSMenuItem.title), #selector(NSMenuItem.titleGuardSetTitle(_:)))],
      installed: &isInstalled)
  }
}

extension NSMenuItem {
  // Nonisolated for calls inside AppKit animation blocks.
  @objc nonisolated fileprivate func titleGuardSetTitle(_ title: String?) {
    #if DEBUG
      if title == nil { ChaosLog.recordNilMenuTitle() }
    #endif
    titleGuardSetTitle(title ?? "")
  }
}
