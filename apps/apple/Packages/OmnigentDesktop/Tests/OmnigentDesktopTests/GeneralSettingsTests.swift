#if os(macOS)
  import Observation
  import AppKit
  import Foundation
  import OmnigentPlatform
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import Testing

  @testable import OmnigentDesktop

  /// Settings' General tab and the window that holds every tab.
  @MainActor
  @Suite("Settings tabs", .serialized)
  struct GeneralSettingsTests {
    init() { DesktopSideEffects.reset() }

    private func managed(
      _ values: [String: Any], forced: Bool = false, domains: [String] = ["ai.omnigent.mac"]
    ) -> ManagedPreferences {
      ManagedPreferences(
        domains: domains, readValue: { key, domain in domain == domains[0] ? values[key] : nil },
        readForced: { _, _ in forced })
    }

    private func general(
      _ fixture: DesktopFixture, managed: ManagedPreferences? = nil, recents: [URL] = []
    ) -> OffscreenWindow<NSView> {
      OffscreenWindow(
        GeneralSettingsTab(
          preferences: fixture.desktop.preferences,
          managed: managed ?? fixture.desktop.managedPreferences, recentServers: recents
        ).makeView(),
        width: 580, height: 500)
    }

    private func pickerMenu<Content>(_ screen: OffscreenWindow<Content>) throws -> NSMenu {
      let picker = try #require(screen.controlFrames.first)
      return try screen.openMenu(CGPoint(x: picker.midX, y: picker.midY))
    }

    @Test("General measures its settings at the viewport width as the window resizes")
    func formViewport() async throws {
      let fixture = try DesktopFixture()
      defer { fixture.cleanUp() }
      var widths: [CGFloat] = []
      let screen = OffscreenWindow(
        GeneralSettingsTab(
          preferences: fixture.desktop.preferences, managed: fixture.desktop.managedPreferences,
          recentServers: [],
          browserSettings: {
            [
              DesktopSettingsSection(
                content: NativeSettingsContent(
                  makeView: { NSView() }, update: { _, _ in },
                  height: { _, width in
                    widths.append(width)
                    return 40
                  }))
            ]
          }
        ).makeView(),
        width: 600, height: 300)
      defer { screen.close() }
      await flush(screen)
      let wide = try #require(widths.last)
      screen.window.setContentSize(CGSize(width: 420, height: 300))
      await flush(screen)
      let narrow = try #require(widths.last)
      #expect(wide > 500 && narrow > 300 && narrow < wide)
      #expect(widths.allSatisfy { $0 > 1 })
    }

    @Test("General keeps keyboard editing and accessibility across sections")
    func nativeDocumentKeyboard() async throws {
      let screen = OffscreenWindow(keyboardSettings(), width: 470, height: 260)
      defer { screen.close() }
      await flush(screen)
      let fields = screen.allViews.compactMap { $0 as? NSTextField }.filter(\.isEditable)
      let first = try #require(fields.first { $0.stringValue == "First" })
      let last = try #require(fields.first { $0.stringValue == "Last" })
      let scroll = try #require(first.enclosingScrollView)
      #expect(last.enclosingScrollView === scroll)
      #expect(first.accessibilityIdentifier() == "settings.first")
      #expect((scroll.documentView?.frame.height ?? 0) > scroll.contentSize.height)
      #expect(screen.window.makeFirstResponder(first))
      screen.window.recalculateKeyViewLoop()
      try screen.press(keyCode: 48, characters: "\t")
      #expect(last.currentEditor() === screen.window.firstResponder)
      #expect(await settle(screen) { scroll.contentView.bounds.minY > 0 })
      try screen.press(keyCode: 48, characters: "\u{19}", modifiers: .shift)
      #expect(first.currentEditor() === screen.window.firstResponder)
    }

    @Test("Changes inside a retained settings row resize its scrolling document")
    func retainedRowHeight() async throws {
      let expansion = RowExpansion()
      let screen = OffscreenWindow(
        MacGeneralSettingsForm { _ in
          var rows = [
            NativeSettingsContent(
              reuseID: "draft",
              makeView: { NSTextField(string: "Draft") },
              update: { _, _ in }, height: { _, _ in 24 })
          ]
          if expansion.expanded {
            rows += (0..<12).map { SettingsValueRow.content("Additional setting \($0)") }
          }
          return [DesktopSettingsSection("Detail", rows: rows)]
        }, width: 420, height: 180)
      defer { screen.close() }
      await flush(screen)
      let field = try #require(
        screen.allViews.compactMap { $0 as? NSTextField }.first { $0.isEditable })
      let document = try #require(field.enclosingScrollView?.documentView)
      let initial = document.frame.height
      #expect(screen.window.makeFirstResponder(field))
      expansion.expanded = true
      #expect(await settle(screen) { document.frame.height > initial + 80 })
      #expect(field.currentEditor() === screen.window.firstResponder)
      expansion.expanded = false
      #expect(await settle(screen) { document.frame.height == initial })
    }

    @Observable final class RowExpansion { var expanded = false }

    private func keyboardSettings() -> NSView {
      MacGeneralSettingsForm { _ in
        let first = NativeSettingsContent(
          makeView: {
            let field = NSTextField(string: "First")
            field.setAccessibilityIdentifier("settings.first")
            return field
          },
          update: { _, _ in }, height: { field, _ in field.intrinsicContentSize.height })
        let last = NativeSettingsContent(
          makeView: { NSTextField(string: "Last") },
          update: { _, _ in }, height: { field, _ in field.intrinsicContentSize.height })
        let rows = (0..<12).map { SettingsValueRow.content("Setting \($0)") }
        return [
          DesktopSettingsSection("First group", rows: [first]),
          DesktopSettingsSection("Following group", rows: rows + [last]),
        ]
      }
    }

    @Test("new windows default to the server picker and can pick a recent server")
    func recentDefault() async throws {
      let fixture = try DesktopFixture()
      defer { fixture.cleanUp() }
      let recent = try url("https://recent.test")
      let screen = general(fixture, recents: [recent])
      defer { screen.close() }
      await flush(screen)
      let menu = try pickerMenu(screen)
      #expect(screen.titles(menu).contains("Server picker"))
      #expect(screen.titles(menu).contains("recent.test"))
      try screen.choose("recent.test", in: menu)
      await flush(screen)
      #expect(fixture.desktop.preferences.defaultServerURL == recent)
      try screen.choose("Server picker", in: try pickerMenu(screen))
      await flush(screen)
      #expect(fixture.desktop.preferences.defaultServerURL == nil)
    }

    @Test("servers with the same host keep their distinct destinations")
    func distinctDestinations() async throws {
      let fixture = try DesktopFixture()
      defer { fixture.cleanUp() }
      let first = try url("https://recent.test/first")
      let second = try url("https://recent.test/second")
      let screen = general(fixture, recents: [first, second])
      defer { screen.close() }
      await flush(screen)
      let popup = try #require(screen.allViews.compactMap { $0 as? NSPopUpButton }.first)
      #expect(popup.numberOfItems == 1)
      let menu = try pickerMenu(screen)
      let matches = menu.items.filter { $0.title == "recent.test" }
      #expect(matches.compactMap { $0.representedObject as? URL } == [first, second])
      let item = try #require(matches.last)
      menu.performActionForItem(at: menu.index(of: item))
      await flush(screen)
      #expect(fixture.desktop.preferences.defaultServerURL == second)
      let reopened = try pickerMenu(screen)
      #expect(popup.selectedItem?.representedObject as? URL == second)
      try screen.choose("Server picker", in: reopened)
      await flush(screen)
      #expect(fixture.desktop.preferences.defaultServerURL == nil)
      let unlisted = try url("https://gone.test/elsewhere")
      fixture.desktop.preferences.defaultServerURL = unlisted
      #expect(await settle(screen) { popup.titleOfSelectedItem == unlisted.absoluteString })
    }

    @Test("organization servers lead the list and aren't repeated as recents")
    func organizationServers() async throws {
      let fixture = try DesktopFixture()
      defer { fixture.cleanUp() }
      let preferences = managed(["serverUrls": ["https://corp.test"]])
      let screen = general(
        fixture, managed: preferences,
        recents: [try url("https://corp.test/"), try url("https://other.test")])
      defer { screen.close() }
      await flush(screen)
      let titles = screen.titles(try pickerMenu(screen))
      #expect(titles.contains("Provided by your organization"))
      #expect(titles.contains("corp.test"))
      #expect(titles.filter { $0 == "corp.test" }.count == 1)
      #expect(titles.contains("other.test"))
    }

    @Test("a saved default that's no longer listed still shows as itself")
    func unlistedDefault() async throws {
      let fixture = try DesktopFixture()
      defer { fixture.cleanUp() }
      fixture.desktop.preferences.defaultServerURL = try url("https://gone.test/x")
      let screen = general(fixture)
      defer { screen.close() }
      await flush(screen)
      #expect(screen.titles(try pickerMenu(screen)).contains("https://gone.test/x"))
    }

    @Test("a bad organization list is ignored, and the tab says why")
    func badOrganizationList() async throws {
      let fixture = try DesktopFixture()
      defer { fixture.cleanUp() }
      let screen = general(fixture, managed: managed(["serverUrls": "not a list"]))
      defer { screen.close() }
      #expect(await settle(screen) { (try? screen.allText().contains("was ignored")) == true })
      #expect(try screen.allText().contains("ai.omnigent.mac serverUrls is not a list"))
    }

    @Test("the Settings window opens on General and each tab shows its form")
    func window() async throws {
      let fixture = try DesktopFixture()
      defer { fixture.cleanUp() }
      let extra = SettingsTabItem("Extra", systemImage: "star", isWide: true) { _ in
        NSTextField(labelWithString: "Extra content")
      }
      #expect(extra.id == "Extra")
      let screen = OffscreenWindow(
        OmnigentSettingsView(desktop: fixture.desktop, extraTabs: [extra]) {
          [DesktopSettingsSection(rows: [SettingsValueRow.content("Browser section")])]
        }.makeView(),
        width: 700, height: 800)
      defer { screen.close() }
      await flush(screen)
      #expect(try screen.allText().contains("Browser section"))
      let tabs = try #require(screen.allViews.compactMap { $0 as? NSSegmentedControl }.first)
      let frame = tabs.convert(tabs.bounds, to: screen.host)
      let width = frame.width / CGFloat(tabs.segmentCount)
      let expected = [
        (1, "A turn finishes"), (2, "Extra content"), (3, "Data directory"),
        (4, "Managed by your organization"),
      ]
      for (segment, text) in expected {
        try screen.click(
          CGPoint(x: frame.minX + width * (CGFloat(segment) + 0.5), y: frame.midY))
        await flush(screen)
        #expect(try screen.allText().contains(text), "\(text)")
      }
    }

    @Test("Settings can be opened at a tab from outside")
    func selection() async throws {
      let fixture = try DesktopFixture()
      defer { fixture.cleanUp() }
      var tab = SettingsTabID.advanced
      let binding = NativeValue(get: { tab }, set: { tab = $0 })
      let screen = OffscreenWindow(
        OmnigentSettingsView(desktop: fixture.desktop, selection: binding).makeView(),
        width: 700, height: 800)
      defer { screen.close() }
      await flush(screen)
      #expect(screen.allViews.contains { ($0 as? NSButton)?.title == "Reset Window Position" })
      let plain = OffscreenWindow(
        OmnigentSettingsView(desktop: fixture.desktop).makeView(), width: 700, height: 800)
      defer { plain.close() }
      await flush(plain)
      #expect(try plain.allText().contains("New windows open on"))
    }
  }
#endif
