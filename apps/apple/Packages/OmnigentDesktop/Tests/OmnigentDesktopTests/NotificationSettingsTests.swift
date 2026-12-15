#if os(macOS)
  import Observation
  import AppKit
  import Foundation
  import OmnigentPlatform
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import Testing

  @testable import OmnigentDesktop

  /// Settings > Notifications: what to notify about, the sound and the permission.
  @MainActor
  @Suite("Notification settings", .serialized)
  struct NotificationSettingsTests {
    init() { DesktopSideEffects.reset() }

    private func notifications(
      _ fixture: DesktopFixture, isAvailable: Bool = false
    ) -> OffscreenWindow<NSView> {
      OffscreenWindow(
        NotificationSettingsTab(
          preferences: fixture.desktop.preferences, notifications: fixture.desktop.notifications,
          isAvailable: isAvailable
        ).makeView(),
        width: 580, height: 640)
    }

    @Test("each notification switch changes its own preference")
    func notificationSwitches() async throws {
      let fixture = try DesktopFixture()
      defer { fixture.cleanUp() }
      let preferences = fixture.desktop.preferences
      let screen = notifications(fixture)
      defer { screen.close() }
      await flush(screen)
      #expect(try screen.allText().contains("Unavailable outside the app"))
      let toggles = screen.allViews.compactMap { $0 as? NSSwitch }
      #expect(toggles.count == 4)
      func toggle(_ title: String) throws -> NSSwitch {
        try #require(toggles.first { $0.accessibilityLabel() == title })
      }
      try screen.click(try toggle("A turn finishes"))
      #expect(!preferences.notifyTurnEnded)
      #expect(preferences.notifyElicitations)
      try screen.click(try toggle("An agent asks for input"))
      #expect(!preferences.notifyElicitations)
      try screen.click(try toggle("A runner goes offline"))
      #expect(!preferences.notifyRunnerOffline)
      #expect(!preferences.soundEnabled)
      let sounds = try #require(screen.allViews.compactMap { $0 as? NSPopUpButton }.first)
      #expect(!sounds.isEnabled)
      try screen.click(try toggle("Play sound"))
      #expect(sounds.isEnabled)
      #expect(preferences.soundEnabled)
    }

    @Test("the sound menu waits for Play sound, then choosing one previews it")
    func soundChoice() async throws {
      let fixture = try DesktopFixture()
      defer { fixture.cleanUp() }
      let preferences = fixture.desktop.preferences
      preferences.soundEnabled = true
      let screen = notifications(fixture)
      defer { screen.close() }
      await flush(screen)
      let picker = try #require(screen.controlFrames.last)
      let menu = try screen.openMenu(CGPoint(x: picker.midX, y: picker.midY))
      #expect(screen.titles(menu).contains("Basso"))
      try screen.choose("Basso", in: menu)
      await flush(screen)
      #expect(preferences.soundName == "Basso")
      #expect(DesktopSideEffects.state.playedSounds == ["Basso"])
    }

    @Test("a sound that won't play says so")
    func soundFails() async throws {
      let fixture = try DesktopFixture()
      defer { fixture.cleanUp() }
      fixture.desktop.preferences.soundEnabled = true
      DesktopSideEffects.state.soundsPlay = false
      let screen = notifications(fixture)
      defer { screen.close() }
      await flush(screen)
      let picker = try #require(screen.controlFrames.last)
      let menu = try screen.openMenu(CGPoint(x: picker.midX, y: picker.midY))
      try screen.choose("Tink", in: menu)
      await flush(screen)
      #expect(try screen.allText().contains("Could not play Tink."))
    }

    @MainActor @Observable final class Search {
      var request: SettingsRowRequest?
    }

    @Test("Settings search reveals and refocuses the retained sound switch")
    func findSound() async throws {
      let search = Search()
      let anchor = "settings.notifications.play-sound"
      search.request = SettingsRowRequest(anchor: anchor)
      let fixture = try DesktopFixture()
      defer { fixture.cleanUp() }
      var context = NativeViewContext()
      context.requestedSettingsRow = search.request
      context.foundSettingsRow = NativeValue(
        get: { nil },
        set: { found in
          if search.request == found { search.request = nil }
        })
      let form = NotificationSettingsTab(
        preferences: fixture.desktop.preferences, notifications: fixture.desktop.notifications,
        isAvailable: false
      ).makeView(in: context)
      let screen = OffscreenWindow(form, width: 400, height: 140)
      defer { screen.close() }
      let control = try #require(
        screen.allViews.compactMap { $0 as? NSSwitch }.first {
          $0.accessibilityIdentifier() == anchor
        })
      let scroll = try #require(control.enclosingScrollView)
      func wasRevealed() -> Bool {
        search.request == nil && screen.activeWindow.firstResponder === control
          && scroll.documentVisibleRect.intersects(
            control.convert(control.bounds, to: scroll.documentView))
      }
      #expect(await settle(screen, until: wasRevealed))
      scroll.contentView.scroll(to: .zero)
      screen.activeWindow.makeFirstResponder(nil)
      search.request = SettingsRowRequest(anchor: anchor)
      context.requestedSettingsRow = search.request
      form.update(in: context)
      #expect(await settle(screen, until: wasRevealed))
    }

    @Test("a saved sound that's gone falls back to the default")
    func missingSound() async throws {
      let fixture = try DesktopFixture()
      defer { fixture.cleanUp() }
      fixture.desktop.preferences.soundName = "Not A Sound"
      let screen = notifications(fixture)
      defer { screen.close() }
      await flush(screen)
      #expect(fixture.desktop.preferences.soundName == SystemSounds.defaultName)
    }

    @Test(
      "the permission line follows what macOS says",
      arguments: [
        (DesktopNotificationCenter.Authorization.unknown, "Checking\u{2026}"),
        (.notDetermined, "Not requested"),
        (.denied, "Off in System Settings"),
        (.authorized, "Allowed"),
        (.provisional, "Delivered quietly"),
      ])
    func permissionLabels(
      authorization: DesktopNotificationCenter.Authorization, label: String
    ) throws {
      let fixture = try DesktopFixture()
      defer { fixture.cleanUp() }
      fixture.desktop.notifications.authorization = authorization
      let screen = notifications(fixture, isAvailable: true)
      defer { screen.close() }
      #expect(try screen.allText().contains(label))
    }

    @Test("Allow Notifications shows why the request failed")
    func allowFails() async throws {
      let fixture = try DesktopFixture()
      defer { fixture.cleanUp() }
      fixture.desktop.notifications.authorization = .notDetermined
      let screen = notifications(fixture, isAvailable: true)
      defer { screen.close() }
      await flush(screen)
      // This process has no bundle, so reading the permission failed on its own.
      #expect(try screen.allText().contains("Could not read notification permission"))
      let allow = try #require(
        screen.allViews.compactMap { $0 as? NSButton }.first {
          $0.title == "Allow Notifications\u{2026}"
        })
      try screen.click(allow)
      #expect(
        await settle(screen) {
          (try? screen.allText().contains("Could not request notification permission")) == true
        })
    }

    @Test("an authorization change updates the action in the same open pane")
    func changePermission() async throws {
      let fixture = try DesktopFixture()
      defer { fixture.cleanUp() }
      let center = fixture.desktop.notifications
      center.authorization = .denied
      let screen = notifications(fixture)
      defer { screen.close() }
      let action = try #require(
        screen.allViews.compactMap { $0 as? NSButton }.first {
          $0.title == "Open Notification Settings\u{2026}"
        })
      center.authorization = .authorized
      #expect(
        await settle(screen) {
          action.isHiddenOrHasHiddenAncestor || !screen.allViews.contains(action)
        })
      center.authorization = .notDetermined
      #expect(
        await settle(screen) {
          screen.allViews.contains(action) && !action.isHiddenOrHasHiddenAncestor
            && !action.isEnabled && action.title == "Allow Notifications\u{2026}"
        })
    }

    @Test("Open Notification Settings goes to System Settings")
    func openSettings() async throws {
      let fixture = try DesktopFixture()
      defer { fixture.cleanUp() }
      fixture.desktop.notifications.authorization = .denied
      let screen = notifications(fixture, isAvailable: true)
      defer { screen.close() }
      await flush(screen)
      let open = try #require(
        screen.allViews.compactMap { $0 as? NSButton }.first {
          $0.title == "Open Notification Settings\u{2026}"
        })
      try screen.click(open)
      let opened = try #require(SystemSideEffects.record.openedURLs.first)
      #expect(opened.scheme == "x-apple.systempreferences")
      #expect(opened.path().contains("Notifications"))
    }
  }

  /// Settings > Advanced: managed values and troubleshooting.
  @MainActor
  @Suite("Advanced settings", .serialized)
  struct AdvancedSettingsTests {
    init() { DesktopSideEffects.reset() }

    private func managed(
      _ values: [String: Any], forced: Bool = false, domains: [String] = ["ai.omnigent.mac"]
    ) -> ManagedPreferences {
      ManagedPreferences(
        domains: domains, readValue: { key, domain in domain == domains[0] ? values[key] : nil },
        readForced: { _, _ in forced })
    }

    private func advanced(_ managed: ManagedPreferences) -> OffscreenWindow<NSView> {
      OffscreenWindow(AdvancedSettingsTab(managed: managed).makeView(), width: 580, height: 560)
    }

    @Test("Advanced lists the organization's servers and where they came from")
    func advancedServers() async throws {
      let screen = advanced(
        managed(["serverUrls": ["https://corp.test"], "databricksInternalFeaturesEnabled": true]))
      defer { screen.close() }
      #expect(await settle(screen) { (try? screen.allText().contains("corp.test")) == true })
      let text = try screen.allText()
      #expect(text.contains("https://corp.test"))
      #expect(text.contains("ai.omnigent.mac"))
      #expect(!text.contains("(profile)"))
      #expect(text.contains("On"))
      #expect(text.contains("Read from the ai.omnigent.mac preference domain."))
      let document = try #require(screen.allViews.compactMap { $0 as? SettingsDocument }.first)
      let server = try #require(document.subviews.first { $0.accessibilityLabel() == "corp.test" })
      #expect(server.accessibilityValue() as? String == "https://corp.test/")
      let fields = server.subviews.compactMap { $0 as? NSTextField }
      let name = try #require(fields.first { $0.stringValue == "corp.test" })
      let address = try #require(fields.first { $0.stringValue == "https://corp.test/" })
      #expect(name.frame.width > 0 && name.frame.maxX < address.frame.minX)
      screen.window.setContentSize(CGSize(width: 190, height: 560))
      await flush(screen)
      #expect(name.frame.maxY < address.frame.minY)
      #expect(server.bounds.contains(address.frame))
    }

    @Test("a forced list is marked as a profile, and two domains are both named")
    func advancedForced() async throws {
      let screen = advanced(
        managed(
          ["serverUrls": ["https://corp.test"]], forced: true,
          domains: ["ai.omnigent.mac", "ai.omnigent.desktop"]))
      defer { screen.close() }
      #expect(await settle(screen) { (try? screen.allText().contains("(profile)")) == true })
      #expect(try screen.allText().contains("ai.omnigent.mac and ai.omnigent.desktop"))
    }

    @Test("bad managed values show as ignored, and a bad flag reads as off with why")
    func advancedFailures() async throws {
      let screen = advanced(
        managed(["serverUrls": 5, "databricksInternalFeaturesEnabled": "yes"]))
      defer { screen.close() }
      #expect(await settle(screen) { (try? screen.allText().contains("Ignored:")) == true })
      let text = try screen.allText()
      #expect(text.contains("serverUrls is not a list"))
      #expect(text.contains("databricksInternalFeaturesEnabled is not a boolean"))
    }

    @Test("every managed preference problem reads as a line")
    func summaries() {
      #expect(
        ManagedPreferencesError.tooManyServers(domain: "d", count: 11).localizedSummary
          == "d serverUrls has 11 entries (at most 10)")
      #expect(
        ManagedPreferencesError.invalidServer(domain: "d", index: 0, reason: "is empty")
          .localizedSummary == "d serverUrls entry 1 is empty")
    }

    @Test("Reset Window Position, Troubleshooting's one control, forgets the saved frame")
    func troubleshooting() async throws {
      let screen = advanced(managed([:], domains: []))
      defer { screen.close() }
      await flush(screen)
      let key = "NSWindow Frame \(ServerWindowMetrics.frameAutosaveName)"
      let previous = UserDefaults.standard.string(forKey: key)
      defer { UserDefaults.standard.set(previous, forKey: key) }
      UserDefaults.standard.set("0 0 100 100 0 0 800 800", forKey: key)
      let reset = try #require(
        screen.allViews.compactMap { $0 as? NSButton }.first {
          $0.title == "Reset Window Position"
        })
      #expect(screen.window.makeFirstResponder(reset))
      try screen.click(reset)
      #expect(UserDefaults.standard.string(forKey: key) == nil)
      #expect(screen.controlFrames.count == 1)
      #expect(try screen.allText().contains("No managed preference domain is read."))
      #expect(try screen.allText().contains("No organization servers are configured."))
    }
  }
#endif
