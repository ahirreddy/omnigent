import AppKit
import OmnigentAppUI
import OmnigentDesktop
import OmnigentUIComponents
import SwiftUI
import Testing

#if OMNIGENT_CHROMIUM
  @testable import OmnigentMac
#else
  @testable import OmnigentMacAppStore
#endif

extension ServerWindowRootTests {
  @Test func appKitRestoresSeparateWindowsOnTheSameServerAndTheConnectScreen() throws {
    let scratch = try TestScratch(launchArguments: ["-OmnigentDemo"])
    defer { scratch.remove() }
    let server = URL(string: ServerSession.demoServerURL)
    let ids = [
      ServerWindowID(serverURL: server), ServerWindowID(serverURL: server),
      ServerWindowID(serverURL: nil),
    ]
    var owners: [PrimaryWorkspaceWindowController] = []
    defer { for owner in owners { owner.close() } }
    for id in ids {
      let visibility = scratch.services.workspace(for: id.instance).sidebarVisibility
      visibility.restore(isHidden: id == ids[0])
      let owner = PrimaryWorkspaceWindowController(
        id: id, registry: scratch.desktop.registry, restoring: true, sidebarVisibility: visibility
      ) {
        ServerWindowRoot(id: $0, services: scratch.services)
      }
      owners.append(owner)
      let window = try #require(owner.window)
      #expect(!window.isVisible)
      #expect(scratch.desktop.registry.entry(id.instance)?.id == id)
      #expect(scratch.desktop.registry.commandWindow(for: window) == id.instance)
      #expect(window.isRestorable)
      #expect(window.restorationClass === PrimaryWorkspaceWindowController.self)
    }
    var restored: [ServerWindowID] = []
    for owner in owners.reversed() {
      let window = try #require(owner.window)
      let identifier = try #require(window.identifier)
      let archive = NSKeyedArchiver(requiringSecureCoding: true)
      owner.window(window, willEncodeRestorableState: archive)
      archive.finishEncoding()
      let state = try NSKeyedUnarchiver(forReadingFrom: archive.encodedData)
      defer { state.finishDecoding() }
      #expect(PrimaryWorkspaceWindowController.restoredID(.init("utility"), state: state) == nil)
      restored.append(
        try #require(PrimaryWorkspaceWindowController.restoredID(identifier, state: state)))
      let hidden = restored.last == ids[0]
      let visibility = WindowSidebarVisibility(defaults: scratch.defaults)
      visibility.restore(isHidden: !hidden)
      PrimaryWorkspaceWindowController.restoreSidebar(visibility, from: state)
      #expect(visibility.isHidden == hidden)
    }
    #expect(restored == Array(ids.reversed()))
  }
}
