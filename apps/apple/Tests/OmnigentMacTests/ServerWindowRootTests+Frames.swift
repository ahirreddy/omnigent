import AppKit
import OmnigentViewTesting
import SwiftUI
import Testing

@testable import OmnigentDesktop

#if OMNIGENT_CHROMIUM
  @testable import OmnigentMac
#else
  @testable import OmnigentMacAppStore
#endif

extension ServerWindowRootTests {
  @Test func aSurvivingWorkspaceKeepsItsFrameAndSavesTheNextLaunch() async throws {
    let scratch = try TestScratch()
    defer { scratch.remove() }
    let name = "WindowFrame-\(UUID().uuidString)"
    defer { NSWindow.removeFrame(usingName: name) }
    let registry = scratch.desktop.registry
    registry.frameAutosaveName = name
    func workspace() -> OffscreenWindow<AnyView> {
      let id = WindowBinding(ServerWindowID(serverURL: nil))
      return OffscreenWindow(
        AnyView(Host(binding: id, services: scratch.services)), styleMask: [.titled, .resizable])
    }
    let first = workspace()
    let second = workspace()
    defer {
      first.close()
      second.close()
    }
    try #require(try await waitFor { registry.frameOwner?.window === first.window })
    #expect(registry.frameOwner?.window !== second.window)
    let visible = try #require(NSScreen.main).visibleFrame
    let firstFrame = visible.insetBy(dx: 64, dy: 64)
    first.window.setFrame(firstFrame, display: false)
    let otherFrame = firstFrame.offsetBy(dx: 28, dy: 32)
    second.window.setFrame(otherFrame, display: false)
    let before = second.window.frame
    first.host.rootView = AnyView(Color.clear)
    await first.settleTasks()
    first.window.close()
    try #require(try await waitFor { registry.frameOwner?.window === second.window })
    #expect(second.window.frame == before)
    let last = otherFrame.insetBy(dx: 9, dy: 7)
    second.window.setFrame(last, display: false)
    let expected = second.window.frame
    second.window.close()

    let reopened = workspace()
    defer { reopened.close() }
    try #require(try await waitFor { reopened.window.frame == expected })
    #expect(reopened.window.frame == expected)
  }
}
