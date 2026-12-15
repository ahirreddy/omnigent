import AppKit
import OmnigentAppUI
import OmnigentDesktop
import OmnigentPlatform
import OmnigentViewTesting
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
  func tabMenuWindow() throws {
    let scratch = try TestScratch()
    defer { scratch.remove() }
    let services = scratch.services
    let registry = services.desktop.registry
    let destination = MenuDestination()
    func tabs(_ id: UUID, settings: SettingsNavigator) -> TabStore {
      let store = TabStore()
      _ = store.open(.newTab)
      _ = store.open(.newTab)
      store.select(position: 0)
      let actions = TabCommandActions(
        selectTab: { store.select(position: $0) }, count: store.tabs.count)
      services.tabContext(for: id, settings: settings).reportCommands?(actions)
      return store
    }
    let first = UUID()
    let second = UUID()
    let settings = SettingsNavigator()
    let original = tabs(first, settings: SettingsNavigator())
    let current = tabs(second, settings: settings)
    let screen = OffscreenWindow(NSView())
    defer { screen.close() }
    let other = OffscreenWindow(NSView())
    defer { other.close() }
    registry.attach(screen.window, to: first)
    registry.attach(other.window, to: second)
    destination.window = screen.window
    let source = OmnigentCommands(context: {
      var context = NativeViewContext()
      context.tabCommands = services.menuTabCommands(in: destination.window)
      return context
    })
    let menu = source.menu("Tabs", groups: [.tabs])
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
