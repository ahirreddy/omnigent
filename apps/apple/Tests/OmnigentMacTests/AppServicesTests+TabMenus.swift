import AppKit
import OmnigentAppUI
import OmnigentDesktop
import OmnigentViewTesting
import SwiftUI
import Testing

@testable import OmnigentUIComponents

#if OMNIGENT_CHROMIUM
  @testable import OmnigentMac
#else
  @testable import OmnigentMacAppStore
#endif

extension AppServicesTests {
  private final class MenuDestination {
    weak var window: NSWindow?
  }

  @Test("A cached AppKit menu selects a tab only in its current native window")
  func tabMenuWindow() async throws {
    let scratch = try TestScratch()
    defer { scratch.remove() }
    let services = scratch.services
    let registry = services.desktop.registry
    let destination = MenuDestination()
    func tabs(_ id: UUID, settings: SettingsNavigator) -> (TabStore, TabCommandActions) {
      let store = TabStore()
      _ = store.open(.newTab)
      _ = store.open(.newTab)
      store.select(position: 0)
      let actions = TabCommandActions(
        selectTab: { store.select(position: $0) }, count: store.tabs.count)
      services.tabContext(for: id, settings: settings).reportCommands?(actions)
      return (store, actions)
    }
    let first = UUID()
    let second = UUID()
    let settings = SettingsNavigator()
    let (original, offered) = tabs(first, settings: SettingsNavigator())
    let (current, _) = tabs(second, settings: settings)
    let screen = OffscreenWindow(
      Menu("Tabs") {
        TabMenuItems(
          actions: offered, resolve: { services.menuTabCommands(in: destination.window) })
      }.frame(width: 180, height: 40).serverWindowLifetime(first, registry: registry))
    defer { screen.close() }
    let other = OffscreenWindow(Color.clear.serverWindowLifetime(second, registry: registry))
    defer { other.close() }
    await screen.settleTasks()
    await other.settleTasks()
    destination.window = screen.window
    let frame = try #require(screen.controlFrames.first)
    let menu = try screen.openMenu(CGPoint(x: frame.midX, y: frame.midY))
    let initial = try #require(original.selectedID)
    let target = try #require(current.tabs.dropFirst().first?.id)
    destination.window = other.window
    registry.setKey(first, isKey: true)
    try screen.choose("Select Tab 2", in: menu)
    #expect(original.selectedID == initial)
    #expect(current.selectedID == target)
    settings.open()
    try screen.choose("Select Tab 1", in: menu)
    #expect(current.selectedID == target)
    destination.window = nil
    try screen.choose("Select Tab 2", in: menu)
    #expect(original.selectedID == initial)
  }
}
