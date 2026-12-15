import AppKit
import OmnigentDesktop
import OmnigentPlatform
import OmnigentUIComponents

/// View > Show Browser opens a new browser tab in the key server window.
struct BrowserCommands {
  @WindowCommandValue(\.tabCommands) private var tabs

  func append(to menu: NSMenu) {
    menu.desktopAction(
      "Show Browser", key: "b", modifiers: [.command, .option],
      perform: tabs?.openBrowser)
  }
}
