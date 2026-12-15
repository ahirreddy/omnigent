extension DesktopController {
  /// Shows the logs when AppKit already owns the workspace window opener.
  public func showServerLogs() {
    serverLogs.present()
  }

  func showServerLogs(openServerWindow: @escaping (ServerWindowID) -> Void) {
    router.attachWindowOpener(openServerWindow)
    showServerLogs()
  }
}
