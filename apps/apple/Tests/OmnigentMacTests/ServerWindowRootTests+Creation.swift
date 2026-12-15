import AppKit
import OmnigentAppUI
import OmnigentDesktop
import OmnigentUIComponents
import Testing

#if OMNIGENT_CHROMIUM
  @testable import OmnigentMac
#else
  @testable import OmnigentMacAppStore
#endif

extension ServerWindowRootTests {
  @Test func appKitConnectsAndNavigatesWithoutMountedContent() async throws {
    let scratch = try TestScratch(launchArguments: ["-OmnigentDemo"])
    defer { scratch.remove() }
    let id = ServerWindowID(serverURL: URL(string: ServerSession.demoServerURL))
    let workspace = scratch.services.workspace(for: id.instance)
    let owner = PrimaryWorkspaceWindowController(
      id: id, registry: scratch.desktop.registry, restoring: false
    ) {
      ServerWindowRoot(id: $0, services: scratch.services)
    }
    defer { owner.close() }
    let window = try #require(owner.window)
    window.contentViewController = nil
    #expect(try await waitFor { workspace.session?.isSignedIn == true })
    let session = try #require(workspace.session)
    workspace.selection = .session("demo-notes")
    #expect(try await waitFor { session.tabs.page == workspace.selection })
    #expect(session.openSessionIDs.contains("demo-notes"))
    #expect(!window.isVisible)
  }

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
    // Settings was requested before any of the restored windows had mounted its content.
    scratch.desktop.router.requestWindow = {}
    scratch.desktop.router.showSettings()
    for id in ids {
      let workspace = scratch.services.workspace(for: id.instance)
      workspace.sidebarVisibility.restore(isHidden: id == ids[0])
      workspace.transcriptStyle = id == ids[0] ? "cli" : id == ids[1] ? "chat" : ""
      let owner = PrimaryWorkspaceWindowController(
        id: id, registry: scratch.desktop.registry, restoring: true
      ) {
        ServerWindowRoot(id: $0, services: scratch.services)
      }
      owners.append(owner)
      let window = try #require(owner.window)
      #expect(!window.isVisible)
      #expect(window.delegate === owner)
      #expect(owner.windowShouldClose(window))
      #expect(workspace.settings.isPresented == (id == ids[0]))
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
      checkPreferences(in: state, id: restored.last, ids: ids, defaults: scratch.defaults)
    }
    #expect(restored == Array(ids.reversed()))
  }

  private func checkPreferences(
    in state: NSCoder, id: ServerWindowID?, ids: [ServerWindowID], defaults: UserDefaults
  ) {
    let hidden = id == ids[0]
    let workspace = ServerWindowWorkspace(defaults: defaults)
    workspace.sidebarVisibility.restore(isHidden: !hidden)
    PrimaryWorkspaceWindowController.restorePreferences(workspace, from: state)
    #expect(workspace.sidebarVisibility.isHidden == hidden)
    #expect(workspace.transcriptStyle == (hidden ? "cli" : id == ids[1] ? "chat" : ""))
  }
}
