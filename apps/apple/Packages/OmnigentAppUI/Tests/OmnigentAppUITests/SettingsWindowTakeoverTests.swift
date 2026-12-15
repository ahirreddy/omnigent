#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import Testing

  @testable import OmnigentAppUI

  /// A view that takes the keyboard, as a composer does.
  private final class KeyboardTarget: NSView {
    override var acceptsFirstResponder: Bool { true }
  }

  @Suite("A window under its Settings page", .serialized, .timeLimit(.minutes(1)))
  @MainActor
  struct SettingsWindowTakeoverTests {
    private let navigator = SettingsNavigator()

    @Test("the page takes the keyboard from the content, and gives it back on leaving")
    func keyboard() async throws {
      SystemSideEffects.reset()
      let host = SettingsPageHost(
        navigator: navigator, page: { _ in NSTextField(labelWithString: "Settings page") })
      host.show(KeyboardTarget())
      let screen = OffscreenWindow(host, width: 400, height: 300)
      defer { screen.close() }
      let target = try #require(
        screen.allViews.first { $0 is KeyboardTarget })
      #expect(screen.window.makeFirstResponder(target))

      navigator.open()
      await screen.settleTasks()
      #expect(screen.window.firstResponder === screen.window)
      navigator.close()
      await screen.settleTasks()
      #expect(screen.window.firstResponder === target)

      // Nothing had the keyboard: leaving gives it to nothing.
      #expect(screen.window.makeFirstResponder(nil))
      navigator.open()
      await screen.settleTasks()
      navigator.close()
      await screen.settleTasks()
      #expect(screen.window.firstResponder === screen.window)
    }

    /// A window under a plain Settings page, as the content left it: titled, with a toolbar.
    private func titledWindow() -> OffscreenWindow<NSView> {
      SystemSideEffects.reset()
      let host = SettingsPageHost(
        navigator: navigator, page: { _ in NSTextField(labelWithString: "Settings page") })
      host.show(NSTextField(labelWithString: "Content"))
      let screen = OffscreenWindow(host, width: 400, height: 300)
      // Only a window with a title bar keeps a toolbar.
      screen.window.styleMask.insert(.titled)
      screen.window.title = "Project notes"
      screen.window.toolbar = NSToolbar(identifier: "settings-host-\(UUID().uuidString)")
      return screen
    }

    @Test("the window is titled Settings while the page shows, then as the content titles it")
    func title() async throws {
      let screen = titledWindow()
      defer { screen.close() }
      screen.window.subtitle = "Working"
      navigator.open()
      await screen.settleTasks()
      #expect(screen.window.title == "Settings" && screen.window.subtitle.isEmpty)
      // The covered content renames the window under the page: its turn ended.
      screen.window.title = "Project notes, renamed"
      screen.window.subtitle = "Ready"
      #expect(screen.window.title == "Settings" && screen.window.subtitle.isEmpty)
      navigator.close()
      await screen.settleTasks()
      #expect(screen.window.title == "Project notes, renamed")
      #expect(screen.window.subtitle == "Ready")
    }

    @Test("a window its content happens to call Settings keeps that name after the page")
    func ownTitleKept() async throws {
      let screen = titledWindow()
      defer { screen.close() }
      screen.window.title = "Settings"
      navigator.open()
      await screen.settleTasks()
      navigator.close()
      await screen.settleTasks()
      #expect(screen.window.title == "Settings")
    }

    @Test("the covered content's toolbar is hidden under the page, a new one too, then shown")
    func toolbar() async throws {
      let screen = titledWindow()
      defer { screen.close() }
      let first = try #require(screen.window.toolbar)
      first.autosavesConfiguration = true
      // AppKit keeps a saving toolbar's state under its identifier; the test leaves none.
      defer {
        UserDefaults.standard.removeObject(forKey: "NSToolbar Configuration \(first.identifier)")
      }
      navigator.open()
      await screen.settleTasks()
      #expect(!first.isVisible)
      #expect(!first.autosavesConfiguration, "a quit from Settings must not save it hidden")
      navigator.close()
      await screen.settleTasks()
      #expect(first.isVisible && first.autosavesConfiguration)

      navigator.open()
      await screen.settleTasks()
      #expect(!first.isVisible)
      // The covered content swaps its toolbar under the page: its tabs changed.
      let second = NSToolbar(identifier: "settings-host-\(UUID().uuidString)")
      screen.window.toolbar = second
      #expect(!second.isVisible)
      navigator.close()
      await screen.settleTasks()
      #expect(second.isVisible, "the window's toolbar shows again")
      #expect(first.autosavesConfiguration && !second.autosavesConfiguration)
    }

    @Test("a toolbar the person hid stays hidden after Settings")
    func hiddenToolbarStaysHidden() async throws {
      let screen = titledWindow()
      defer { screen.close() }
      let toolbar = try #require(screen.window.toolbar)
      toolbar.isVisible = false
      navigator.open()
      await screen.settleTasks()
      navigator.close()
      await screen.settleTasks()
      #expect(!toolbar.isVisible)
    }
  }
#endif
