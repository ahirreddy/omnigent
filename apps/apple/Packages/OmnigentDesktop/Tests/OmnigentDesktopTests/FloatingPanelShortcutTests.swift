#if os(macOS)
  import AppKit
  import Foundation
  import OmnigentViewTesting
  import Testing

  @testable import OmnigentDesktop

  /// Stands in for the system's hot keys.
  @MainActor
  final class FakeHotKeys {
    var registered: [HotKeyChord] = []
    var released: [HotKeyChord] = []
    var refuse: SystemHotKeyError?
    var occupied: Set<HotKeyChord> = []
    var actions: [@MainActor () -> Void] = []
    var presses = 0
    var issues: [String] = []

    final class Registration: HotKeyRegistration {
      let release: () -> Void
      init(release: @escaping () -> Void) { self.release = release }
      func unregister() { release() }
    }

    var registrar: HotKeyRegistrar {
      { chord, action throws(SystemHotKeyError) in
        if self.occupied.contains(chord) { throw .inUse(chord.displayText) }
        if let refuse = self.refuse { throw refuse }
        self.registered.append(chord)
        self.actions.append(action)
        return Registration { self.released.append(chord) }
      }
    }
  }

  @Suite("Floating New Agent panel: its system-wide shortcut")
  @MainActor
  struct FloatingPanelShortcutTests {
    private func defaults() throws -> UserDefaults {
      let name = "floating-panel-\(UUID().uuidString)"
      let defaults = try #require(UserDefaults(suiteName: name))
      defaults.removePersistentDomain(forName: name)
      return defaults
    }

    @Test("General offers the native shortcut switch and the available replacement")
    func shortcutSwitch() async throws {
      let keys = FakeHotKeys()
      keys.occupied = [.newAgentPanelDefault]
      let store = try defaults()
      let shortcut = FloatingPanelShortcut(
        defaults: store, reportIssue: { _ in }, register: keys.registrar)
      let screen = OffscreenWindow(
        GeneralSettingsTab(
          preferences: DesktopPreferences(defaults: store),
          managed: ManagedPreferences(domains: []),
          recentServers: [], floatingPanel: shortcut
        ).makeView(),
        width: 470, height: 510)
      defer { screen.close() }
      await screen.settleTasks()
      #expect(!screen.allViews.contains { $0 is FloatingShortcutControls })
      shortcut.isAvailable = true
      await screen.settleTasks()
      let controls = try #require(
        screen.allViews.compactMap { $0 as? FloatingShortcutControls }.first)
      #expect(unsafe controls.superview is SettingsDocument)
      let toggle = try #require(controls.subviews.compactMap { $0 as? NSSwitch }.first)
      #expect(toggle.accessibilityLabel() == "Open New Agent from anywhere")
      let warning = try #require(
        controls.subviews.compactMap { $0 as? NSTextField }.first {
          $0.accessibilityIdentifier() == "settings.floating-panel.problem"
        })
      #expect(!warning.isHidden && warning.stringValue == shortcut.problem)
      let suggestion = try #require(
        controls.subviews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == "settings.floating-panel.suggestion"
        })
      let next = try #require(shortcut.suggestion)
      try screen.click(suggestion)
      #expect(shortcut.activeChord == next)
      #expect(suggestion.isHidden && warning.isHidden)
      try screen.click(toggle)
      #expect(shortcut.setting == .off)
      #expect(controls.subviews.compactMap { $0 as? NSButton }.allSatisfy { $0.isHidden })
      try screen.click(toggle)
      #expect(shortcut.setting == .chord(.newAgentPanelDefault))
      #expect(!suggestion.isHidden && !warning.isHidden)
      shortcut.setting = .off
      await screen.settleTasks()
      #expect(toggle.state == .off)
      #expect(suggestion.isHidden && warning.isHidden)
    }

    @Test("The recorder rejects plain keys, accepts a chord and stops on Escape or removal")
    func recorder() async throws {
      let keys = FakeHotKeys()
      let store = try defaults()
      let shortcut = FloatingPanelShortcut(
        defaults: store, reportIssue: { _ in }, register: keys.registrar)
      shortcut.isAvailable = true
      let screen = OffscreenWindow(
        GeneralSettingsTab(
          preferences: DesktopPreferences(defaults: store),
          managed: ManagedPreferences(domains: []),
          recentServers: [], floatingPanel: shortcut
        ).makeView(),
        width: 380, height: 360)
      defer { screen.close() }
      await screen.settleTasks()
      let controls = try #require(
        screen.allViews.compactMap { $0 as? FloatingShortcutControls }.first)
      let recorder = try #require(
        controls.subviews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == "settings.floating-panel.shortcut"
        })
      try screen.click(recorder)
      #expect(shortcut.isRecording && shortcut.activeChord == nil)
      #expect(recorder.accessibilityLabel() == "Recording a shortcut")
      controls.record(keyCode: 40, flags: [], characters: "k")
      #expect(
        controls.subviews.compactMap { $0 as? NSTextField }.contains {
          !$0.isHidden && $0.stringValue == "Include Command, Control or Option."
        })
      controls.record(keyCode: 53, flags: [], characters: nil)
      #expect(shortcut.activeChord == .newAgentPanelDefault)
      try screen.click(recorder)
      controls.record(keyCode: 40, flags: [.control, .option], characters: "k")
      #expect(shortcut.activeChord?.displayText == "⌃⌥K")
      #expect(recorder.title == "⌃⌥K")
      try screen.click(recorder)
      let current = shortcut.setting
      shortcut.setting = .off
      await screen.settleTasks()
      #expect(!shortcut.isRecording && recorder.isHidden)
      shortcut.setting = current
      await screen.settleTasks()
      try screen.click(recorder)
      shortcut.isAvailable = false
      await screen.settleTasks()
      #expect(!shortcut.isRecording)
      #expect(!screen.allViews.contains { $0 is FloatingShortcutControls })
      shortcut.isAvailable = true
      #expect(shortcut.activeChord?.displayText == "⌃⌥K")
    }

    @Test("A chord reads as the menu bar writes it and needs Command, Control or Option")
    func chords() {
      #expect(HotKeyChord.newAgentPanelDefault.displayText == "⇧⌘Space")
      let recorded = HotKeyChord(keyCode: 49, flags: [.control, .option], characters: " ")
      #expect(recorded?.displayText == "⌃⌥Space")
      #expect(HotKeyChord(keyCode: 40, flags: [.command, .shift], characters: "k")?.keyName == "K")
      #expect(HotKeyChord(keyCode: 40, flags: [.shift], characters: "k") == nil)
      #expect(HotKeyChord(keyCode: 40, flags: [], characters: "k") == nil)
      #expect(SystemHotKey.carbonModifiers([.command, .shift]) == 256 | 512)
    }

    @Test("Registered only while a server offers the panel, ⇧⌘Space unless changed")
    func registersWhileAvailable() throws {
      let keys = FakeHotKeys()
      let shortcut = FloatingPanelShortcut(
        defaults: try defaults(), reportIssue: { _ in }, register: keys.registrar)
      shortcut.onPress = { keys.presses += 1 }
      #expect(keys.registered.isEmpty)
      shortcut.isAvailable = true
      #expect(keys.registered == [.newAgentPanelDefault])
      keys.actions.first?()
      #expect(keys.presses == 1)
      shortcut.isAvailable = false
      #expect(keys.released == [.newAgentPanelDefault])
      #expect(shortcut.activeChord == nil)
    }

    @Test("Recording releases the chord; a new chord and off are saved")
    func recordAndSave() throws {
      let store = try defaults()
      let keys = FakeHotKeys()
      let shortcut = FloatingPanelShortcut(
        defaults: store, reportIssue: { _ in }, register: keys.registrar)
      shortcut.isAvailable = true
      shortcut.isRecording = true
      #expect(keys.released == [.newAgentPanelDefault])
      let other = try #require(
        HotKeyChord(keyCode: 49, flags: [.control, .option], characters: " "))
      shortcut.setting = .chord(other)
      shortcut.isRecording = false
      #expect(keys.registered.last == other)
      #expect(FloatingPanelShortcut.load(store).setting == .chord(other))
      shortcut.setting = .off
      #expect(keys.released.last == other)
      #expect(FloatingPanelShortcut.load(store).setting == .off)
    }

    @Test("A replacement is probed, released, and registered only when the user chooses it")
    func suggestsFreeChord() throws {
      let keys = FakeHotKeys()
      let first = HotKeyChord(
        keyCode: 49, modifiers: [.control, .option, .shift], keyName: "Space")
      keys.occupied = [.newAgentPanelDefault, first]
      let shortcut = FloatingPanelShortcut(
        defaults: try defaults(), reportIssue: { _ in }, register: keys.registrar)
      shortcut.isAvailable = true
      let next = try #require(shortcut.suggestion)
      #expect(next.keyName == "K")
      #expect(keys.released == [next])
      #expect(shortcut.activeChord == nil)
      shortcut.setting = .chord(next)
      #expect(shortcut.activeChord == next)
      #expect(shortcut.suggestion == nil)
      #expect(shortcut.problem == nil)
    }

    @Test("A chord the system refuses says why and is reported")
    func refused() throws {
      let keys = FakeHotKeys()
      keys.refuse = .inUse("⇧⌘Space")
      let shortcut = FloatingPanelShortcut(
        defaults: try defaults(), reportIssue: { keys.issues.append("\($0)") },
        register: keys.registrar)
      shortcut.isAvailable = true
      #expect(shortcut.problem == "Another app already uses ⇧⌘Space.")
      #expect(keys.issues.count == 1)
      #expect(shortcut.activeChord == nil)
    }

    @Test("The panel sits centred a fifth of the way down; Omnigent's windows hide it")
    func placementAndHiding() {
      let origin = FloatingPanelController.origin(
        size: CGSize(width: 680, height: 200), in: CGRect(x: 0, y: 0, width: 1440, height: 900))
      #expect(origin == CGPoint(x: 380, y: 520))
      let panel = NSPanel()
      let window = NSWindow()
      #expect(!FloatingPanelController.hidesFor(panel, panel: panel))
      #expect(FloatingPanelController.hidesFor(window, panel: panel))
      #expect(!FloatingPanelController.hidesFor(NSOpenPanel(), panel: panel))
      #expect(FloatingPanelController.isBareEscape(keyCode: 53, modifiers: []))
      #expect(!FloatingPanelController.isBareEscape(keyCode: 53, modifiers: .command))
    }
  }
#endif
