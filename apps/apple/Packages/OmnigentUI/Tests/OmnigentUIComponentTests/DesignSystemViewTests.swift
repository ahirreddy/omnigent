#if os(macOS)
  import AppKit
  import OmnigentPlatform
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import SwiftUI
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  /// A transient banner with the state a window keeps it in.
  private struct BannerHost: View {
    let banner: EditedValue<TransientBanner?>
    let action: (@MainActor (TransientBanner) -> Void)?

    var body: some View {
      Color.clear.transientBanner(banner.binding, action: action)
    }
  }

  private struct CopyHost: View {
    @Environment(\.copyWithConfirmation) private var copy

    var body: some View {
      VStack {
        Button("Copy") { copy("the text", confirmation: "Link copied") }
        Menu("More") {
          ConfirmedCopyButton(
            title: "Copy path", systemImage: "doc", text: "/tmp/a", confirmation: "Path copied")
        }
      }
    }
  }

  /// Stands in for the button keyboard navigation focuses in an alert: it takes the keyboard.
  private final class FocusTaker: NSView {
    override var acceptsFirstResponder: Bool { true }
  }

  @Suite("Design system views, clicked", .serialized)
  @MainActor
  struct DesignSystemViewTests {
    private let log = ActionLog()

    @Test("an alert's text field takes the keyboard from what AppKit focused when it opened")
    func alertFieldTakesTheKeyboard() async throws {
      SystemSideEffects.reset()
      SystemSideEffects.showAlertSheets()
      defer { SystemSideEffects.reset() }
      let screen = OffscreenWindow(
        Color.clear.focusesAlertField(isPresented: true), width: 400, height: 300)
      defer { screen.close() }
      let field = NSTextField(string: "Old title")
      let taker = FocusTaker()
      let accessory = NSStackView(views: [taker, field])
      accessory.frame = NSRect(x: 0, y: 0, width: 240, height: 60)
      let alert = NSAlert()
      alert.messageText = "Rename Session"
      alert.accessoryView = accessory
      alert.addButton(withTitle: "Rename")
      alert.addButton(withTitle: "Cancel")
      alert.window.initialFirstResponder = taker
      alert.beginSheetModal(for: screen.window) { _ in }
      defer {
        if let sheet = screen.window.attachedSheet { screen.window.endSheet(sheet) }
      }

      let focused = await screen.waitUntil {
        guard let editor = field.currentEditor() else { return false }
        return screen.window.attachedSheet?.firstResponder === editor
      }
      #expect(
        focused,
        "first responder \(String(describing: screen.window.attachedSheet?.firstResponder))")
      try screen.type("New")
      #expect(field.stringValue == "New")
    }

    @Test("a banner shows its message and action; the action runs once and hides it")
    func bannerAction() throws {
      SystemSideEffects.reset()
      let banner = EditedValue<TransientBanner?>(
        TransientBanner(message: "Reply sent", actionTitle: "Open"))
      let log = log
      let screen = OffscreenWindow(
        BannerHost(banner: banner) { log.record("run \($0.message)") }, width: 400, height: 200)
      defer { screen.close() }
      #expect(try screen.shows("Reply sent"))
      #expect(try screen.shows("Open"))
      try screen.clickControl(at: 0)
      #expect(log.entries == ["run Reply sent"])
      #expect(banner.value == nil)
    }

    @Test("a banner with no handler offers no action")
    func bannerWithoutAction() throws {
      SystemSideEffects.reset()
      let banner = EditedValue<TransientBanner?>(
        TransientBanner(message: "Done", actionTitle: "Open"))
      let screen = OffscreenWindow(BannerHost(banner: banner, action: nil), width: 400, height: 200)
      defer { screen.close() }
      #expect(try screen.shows("Done"))
      #expect(try !screen.shows("Open"))
    }

    @Test("repeats of a message are different banners, so each restarts the timer")
    func bannerIdentity() {
      let first = TransientBanner(message: "Copied")
      let second = TransientBanner(message: "Copied")
      #expect(first != second)
    }

    @Test("a copy reaches the pasteboard and confirms when the window can show it")
    func copyConfirms() throws {
      SystemSideEffects.reset()
      let screen = OffscreenWindow(CopyHost().copyConfirmations(), width: 400, height: 200)
      defer { screen.close() }
      try screen.clickControl(at: 0)
      #expect(SystemSideEffects.pasteboard.string(forType: .string) == "the text")
      #expect(try screen.shows("Link copied"))
    }

    @Test("a menu's copy item does the same")
    func copyFromMenu() throws {
      SystemSideEffects.reset()
      let screen = OffscreenWindow(CopyHost().copyConfirmations(), width: 400, height: 200)
      defer { screen.close() }
      let more = try #require(screen.controlFrames.last)
      let menu = try screen.openMenu(CGPoint(x: more.midX, y: more.midY))
      try screen.choose("Copy path", in: menu)
      #expect(SystemSideEffects.pasteboard.string(forType: .string) == "/tmp/a")
      #expect(try screen.shows("Path copied"))
    }

    @Test("outside a confirming window a copy only copies")
    func copyAlone() throws {
      SystemSideEffects.reset()
      let screen = OffscreenWindow(CopyHost(), width: 400, height: 200)
      defer { screen.close() }
      try screen.clickControl(at: 0)
      #expect(SystemSideEffects.pasteboard.string(forType: .string) == "the text")
      #expect(try !screen.shows("Link copied"))
    }

    @Test("two windows' copy actions differ, so a view updates when moved between them")
    func copyActionEquality() {
      let presenter = CopyConfirmationPresenter()
      let action = CopyAction(presenter: presenter)
      let sameWindow = CopyAction(presenter: presenter)
      #expect(action == sameWindow)
      #expect(action != CopyAction(presenter: CopyConfirmationPresenter()))
    }

    @Test("a bounded scroll view is as tall as short content, and caps at its limit")
    func boundedScroll() throws {
      SystemSideEffects.reset()
      let short = OffscreenWindow(
        BoundedScrollView(maxHeight: 100) { Color.red.frame(height: 30) }, width: 200, height: 300)
      defer { short.close() }
      short.settle(0.05)
      let shortScroll = try #require(short.allViews.compactMap { $0 as? NSScrollView }.first)
      #expect(shortScroll.frame.height == 30)
      let tall = OffscreenWindow(
        BoundedScrollView(maxHeight: 100) { Color.red.frame(height: 500) }, width: 200, height: 300)
      defer { tall.close() }
      tall.settle(0.05)
      let tallScroll = try #require(tall.allViews.compactMap { $0 as? NSScrollView }.first)
      #expect(tallScroll.frame.height == 100)
    }
  }

  @Suite("Appearance settings, clicked", .serialized)
  @MainActor
  struct DesignSystemThemeSettingsTests {
    private let store: UserDefaults

    init() throws {
      store = try #require(UserDefaults(suiteName: "theme-settings-\(UUID())"))
    }

    private func screen(_ preferences: ThemePreferences) -> OffscreenWindow<some View> {
      settingsForm(store: store, height: 1_600) { ThemeSettingsView(preferences: preferences) }
    }

    @Test("Mode and terminal theme write their keys")
    func modeAndTerminal() throws {
      let preferences = ThemePreferences(defaults: store)
      let screen = screen(preferences)
      defer { screen.close() }
      let mode = try #require(screen.segmentedControls.first)
      try screen.click(segment: 2, of: mode)
      #expect(preferences.mode == AppearancePreference.allCases[2])
      #expect(store.string(forKey: ThemePreferences.modeKey) == preferences.mode.rawValue)
      let terminal = try #require(
        screen.popUps.first { $0.title == TerminalThemePreference.auto.title })
      try screen.choose(TerminalThemePreference.dark.title, inPopUp: terminal)
      #expect(preferences.terminal == .dark)
    }

    @Test("picking a color makes the theme Custom with that color")
    func pickColor() throws {
      let preferences = ThemePreferences(defaults: store)
      let screen = screen(preferences)
      defer { screen.close() }
      let well = try #require(screen.allViews.lazy.compactMap { $0 as? NSColorWell }.first)
      well.color = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
      _ = well.sendAction(well.action, to: well.target)
      screen.settle()
      #expect(preferences.paletteID == "custom")
    }

    @Test("the second color well edits the background tint, and leaves the accent alone")
    func pickTint() throws {
      let preferences = ThemePreferences(defaults: store)
      let base = preferences.theme
      let screen = screen(preferences)
      defer { screen.close() }
      let wells = screen.allViews.compactMap { $0 as? NSColorWell }
      try #require(wells.count == 2)
      wells[1].color = NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)
      _ = wells[1].sendAction(wells[1].action, to: wells[1].target)
      screen.settle()
      #expect(preferences.paletteID == "custom")
      // The window is dark, so the dark variant is the one edited.
      #expect(preferences.custom.darkTint == "#0000ff")
      #expect(preferences.custom.darkAccent == ThemeSettingsView.hex(base.dark.accent))
      #expect(preferences.custom.tint == ThemeSettingsView.hex(base.light.canvas ?? .white))
    }

    @Test("choosing a palette in its pop-up selects it, stores it and describes it")
    func choosePalette() throws {
      let preferences = ThemePreferences(defaults: store)
      let other = try #require(OmnigentTheme.builtIn.last { $0.id != preferences.paletteID })
      let screen = screen(preferences)
      defer { screen.close() }
      let popUp = try #require(
        screen.allViews.compactMap { $0 as? NSPopUpButton }.first {
          $0.accessibilityIdentifier() == "settings.theme"
        })
      try screen.withAccessibilityTree {
        let palette = try screen.accessibilityElement("settings.theme")
        #expect(palette.value(forKey: "accessibilityRole") as? String == "AXPopUpButton")
        #expect(palette.value(forKey: "accessibilityLabel") as? String == "Theme palette")
        #expect(palette.value(forKey: "accessibilityValue") as? String == preferences.theme.name)
      }
      #expect(try screen.titles(inPopUp: popUp) == preferences.themes.map(\.name))
      #expect(popUp.selectedItem?.image != nil)
      try screen.choose(other.name, inPopUp: popUp)
      #expect(preferences.paletteID == other.id)
      #expect(ThemePreferences(defaults: store).paletteID == other.id)
      #expect(try screen.shows(other.blurb))
    }

    @Test("search scrolls to and refocuses the palette and accent switch in a narrow window")
    func findPaletteControls() async throws {
      let preferences = ThemePreferences(defaults: store)
      let request = EditedValue<SettingsRowRequest?>(nil)
      let screen = OffscreenWindow(
        Form { ThemeSettingsView(preferences: preferences) }
          .formStyle(.grouped)
          .defaultAppStorage(store)
          .modifier(SettingsRowScroller(request: request.binding, markStyle: AnyShapeStyle(.tint))),
        width: 420, height: 320)
      defer { screen.close() }
      for anchor in ["settings.theme", "settings.system-accent", "settings.theme"] {
        request.value = SettingsRowRequest(anchor: anchor)
        let revealed = await screen.waitUntil(timeout: .seconds(2)) {
          guard let control = screen.activeWindow.firstResponder as? NSControl,
            control.accessibilityIdentifier() == anchor, let scroll = control.enclosingScrollView
          else { return false }
          return request.value == nil
            && scroll.documentVisibleRect.intersects(
              control.convert(control.bounds, to: scroll.documentView))
        }
        #expect(revealed)
      }
    }

    @Test("a palette says what it is; Custom says what it's based on")
    func palette() throws {
      let preferences = ThemePreferences(defaults: store)
      let screen = screen(preferences)
      defer { screen.close() }
      #expect(try screen.shows(preferences.theme.blurb))
      preferences.paletteID = "custom"
      screen.settle()
      #expect(
        try screen.shows("Based on \(OmnigentTheme.named(preferences.custom.basePalette).name)"))
    }

    @Test("turning on translucent sidebars makes the current preset Custom, based on it")
    func translucentBecomesCustom() throws {
      let preferences = ThemePreferences(defaults: store)
      let base = try #require(OmnigentTheme.builtIn.last)
      preferences.paletteID = base.id
      let screen = screen(preferences)
      defer { screen.close() }
      let toggle = try #require(
        screen.allViews.compactMap { $0 as? NSSwitch }.first {
          $0.accessibilityIdentifier() == "settings.translucent-sidebar"
        })
      toggle.scrollToVisible(toggle.bounds)
      screen.settle()
      try screen.click(toggle)
      #expect(preferences.paletteID == "custom")
      #expect(preferences.custom.translucentSidebar)
      #expect(preferences.custom.basePalette == base.id)
      #expect(preferences.custom.accent == ThemeSettingsView.hex(base.light.accent))
    }

    @Test("the contrast slider edits and reads back a whole number")
    func contrast() throws {
      var custom = CustomTheme.default
      custom.contrast = 42.4
      let preferences = ThemePreferences(defaults: store)
      preferences.custom = custom
      let screen = screen(preferences)
      defer { screen.close() }
      #expect(try screen.shows("42"))
      let slider = try #require(screen.allViews.compactMap { $0 as? NSSlider }.first)
      let frame = slider.convert(slider.bounds, to: screen.host)
      try screen.click(CGPoint(x: frame.maxX - 2, y: frame.midY))
      #expect(preferences.paletteID == "custom")
      #expect(preferences.custom.contrast > 90)
    }

    @Test("a contrast from a hand-edited settings file can't crash Settings")
    func hugeContrast() throws {
      store.set(
        ##"{"accent":"#000000","basePalette":"omni","contrast":1e300,"darkAccent":"#000000","##
          + ##""darkTint":"#000000","tint":"#ffffff","translucentSidebar":false}"##,
        forKey: ThemePreferences.customKey)
      let preferences = ThemePreferences(defaults: store)
      #expect(preferences.custom.contrast == 1e300)
      let screen = screen(preferences)
      defer { screen.close() }
      #expect(try screen.shows("100"))
    }

    @Test("what couldn't be read says so under the section")
    func readErrors() throws {
      store.set("not a mode", forKey: ThemePreferences.modeKey)
      let preferences = ThemePreferences(defaults: store)
      let screen = screen(preferences)
      defer { screen.close() }
      let error = try #require(preferences.readErrors.first)
      #expect(try screen.shows(error.description))
    }
  }
#endif
