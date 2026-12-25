#if OMNIGENT_CHROMIUM
  import AppKit
  import ObjectiveC

  // Skips private VBL scroll monitor resume when its captured window has no screen (Developer ID only).
  enum ScrollMonitorGuard {
    private static var isInstalled = false

    @MainActor @discardableResult
    static func install() -> Bool {
      guard !isInstalled else { return true }
      if let monitor = NSClassFromString("_NSScrollingConcurrentVBLMonitor") {
        isInstalled = guardResume(of: monitor)
      }
      return isInstalled
    }
    @MainActor static func guardResume(of monitor: AnyClass) -> Bool {
      let guarded = #selector(NSObject.scrollMonitorGuardResume)
      guard let original = unsafe class_getInstanceMethod(monitor, NSSelectorFromString("resume")),
        let replacement = unsafe class_getInstanceMethod(NSObject.self, guarded),
        unsafe class_addMethod(
          monitor, guarded, method_getImplementation(replacement),
          method_getTypeEncoding(replacement)),
        let added = unsafe class_getInstanceMethod(monitor, guarded)
      else { return false }
      unsafe method_exchangeImplementations(original, added)
      return true
    }
    nonisolated static func windowHasScreen(_ monitor: NSObject) -> Bool {
      guard monitor.responds(to: NSSelectorFromString("constantData")),
        let data = monitor.value(forKey: "constantData") as? NSObject,
        data.responds(to: NSSelectorFromString("window"))
      else { return true }
      guard let window = data.value(forKey: "window") as? NSWindow else { return false }
      return window.value(forKey: "screen") != nil
    }
  }

  extension NSObject {
    @objc nonisolated fileprivate func scrollMonitorGuardResume() {
      if ScrollMonitorGuard.windowHasScreen(self) { scrollMonitorGuardResume() }
    }
  }
#endif
