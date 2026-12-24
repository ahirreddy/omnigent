import enum OmnigentCoreFFI.SessionListStatus
import Foundation
import OmnigentPlatform
import Testing

@testable import OmnigentUIComponents

#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading

  @testable import OmnigentUITestSupport
#endif

@Suite("Themes")
struct ThemeTests {
  @Test("theme colors resolve from the environment's theme and color scheme")
  func resolution() {
    var environment = NativeViewContext()
    environment.omnigentTheme = .dracula
    environment.colorScheme = .light
    let light = ThemeColor.accent.resolve(in: environment).components
    environment.colorScheme = .dark
    let dark = ThemeColor.accent.resolve(in: environment).components
    #expect(light != dark)
    environment.omnigentTheme = .omni
    let standardDark = ThemeColor.accent.resolve(in: environment).components
    #expect(standardDark != dark)
  }

  @Test("opacity multiplies and roles survive")
  func opacity() {
    let faded = ThemeColor.failure.opacity(0.5).opacity(0.5)
    #expect(faded.alpha == 0.25)
    #expect(faded.role == ThemeColor.failure.role)
  }

  @Test("every web palette keeps the web's id and accent, and Graphite follows them")
  func palettes() {
    #expect(
      OmnigentTheme.builtIn.map(\.id) == [
        "omni", "dracula", "github", "catppuccin", "gruvbox", "solarized", "nord", "graphite",
      ])
    #expect(ThemeSettingsView.hex(OmnigentTheme.graphite.dark.link) == "#6585cc")
    #expect(OmnigentTheme.graphite.dark.canvasGlow == false)
    #expect(ThemeSettingsView.hex(OmnigentTheme.omni.light.accent) == "#df3c85")
    #expect(ThemeSettingsView.hex(OmnigentTheme.dracula.dark.brandAccent) == "#ff79c6")
    #expect(ThemeSettingsView.hex(OmnigentTheme.nord.light.link) == "#355e86")
  }

  @Test("preferences use the web's keys and encodings")
  func persistence() throws {
    let suite = "omnigent.tests.theme.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let preferences = ThemePreferences(defaults: defaults)
    #expect(preferences.paletteID == "omni")
    preferences.mode = .dark
    preferences.paletteID = "dracula"
    preferences.terminal = .light
    #expect(defaults.string(forKey: "web-theme") == "dark")
    #expect(defaults.string(forKey: "omnigent:ui-theme-palette") == "\"dracula\"")
    #expect(defaults.string(forKey: "omnigent:terminal-theme") == "light")
    preferences.paletteID = "omni"
    #expect(defaults.string(forKey: "omnigent:ui-theme-palette") == nil)
    preferences.custom.contrast = 80
    let stored = try #require(defaults.string(forKey: "omnigent:custom-theme"))
    #expect(stored.contains("\"contrast\":80"))
    #expect(ThemePreferences(defaults: defaults).custom.contrast == 80)
  }

  @Test("malformed stored values are reported, not swallowed")
  func malformed() throws {
    let suite = "omnigent.tests.theme.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set("not json", forKey: "omnigent:ui-theme-palette")
    defaults.set("purple", forKey: "web-theme")
    let preferences = ThemePreferences(defaults: defaults)
    #expect(preferences.paletteID == "omni")
    #expect(preferences.readErrors.contains(.malformed(key: "omnigent:ui-theme-palette")))
    #expect(preferences.readErrors.contains(.malformed(key: "web-theme")))
  }

  @Test("the custom theme derives the web's light background")
  func customDerivation() {
    let theme = CustomTheme.default.theme()
    #expect(ThemeSettingsView.hex(theme.light.canvas ?? .black) == "#fffeff")
    #expect(ThemeSettingsView.hex(theme.dark.canvas ?? .white) == "#0e0b19")
    var translucent = CustomTheme.default
    translucent.translucentSidebar = true
    #expect(translucent.theme().light.sidebarTint == nil)
  }

  @Test("unknown stored ids fall back to the standard theme")
  func lookup() {
    #expect(OmnigentTheme.named("does-not-exist") == .omni)
    #expect(OmnigentTheme.named(OmnigentTheme.omni.id) == .omni)
    #expect(AppearancePreference.system.colorScheme == nil)
    #expect(AppearancePreference.dark.colorScheme == .dark)
  }

  @Test("a custom theme survives any contrast, and translucent sidebars drop the tint")
  func customThemeExtremes() {
    for contrast in [-1e9, 0, 50, 100, 1e9, Double.nan, Double.infinity] {
      var custom = CustomTheme.default
      custom.contrast = contrast
      let theme = custom.theme()
      #expect(theme.id == "custom")
      #expect(theme.light.sidebarTint != nil)
    }
    var translucent = CustomTheme.default
    translucent.translucentSidebar = true
    #expect(translucent.theme().light.sidebarTint == nil)
    #expect(translucent.theme().dark.sidebarTint == nil)
    var unknownBase = CustomTheme.default
    unknownBase.basePalette = "no-such-palette"
    #expect(unknownBase.theme().id == "custom")
  }

  @Test("stored palettes decode only as the web writes them")
  func paletteDecoding() throws {
    #expect(try ThemePreferences.decodePalette(nil).get() == OmnigentTheme.omni.id)
    #expect(try ThemePreferences.decodePalette(#""nord""#).get() == "nord")
    #expect(try ThemePreferences.decodePalette(#""custom""#).get() == "custom")
    let malformed = ThemePreferences.ReadError.malformed(key: ThemePreferences.paletteKey)
    for hostile in ["nord", #""not-a-theme""#, "", "{}", "1", "\u{0}"] {
      #expect(ThemePreferences.decodePalette(hostile) == .failure(malformed), "\(hostile)")
    }
    #expect(malformed.description.contains(ThemePreferences.paletteKey))
  }

  @Test("a theme file with a bad value is reported after a reload, and reset clears the report")
  func reloadReportsErrors() throws {
    let store = try #require(UserDefaults(suiteName: "design-system-\(UUID())"))
    let preferences = ThemePreferences(defaults: store)
    #expect(preferences.readErrors.isEmpty)
    store.set("purple", forKey: ThemePreferences.modeKey)
    store.set("{", forKey: ThemePreferences.customKey)
    store.set("neon", forKey: ThemePreferences.terminalKey)
    store.set("not-json", forKey: ThemePreferences.paletteKey)
    preferences.reload(from: store)
    #expect(preferences.readErrors.count == 4)
    #expect(preferences.mode == .system)
    #expect(preferences.terminal == .auto)
    #expect(preferences.paletteID == OmnigentTheme.omni.id)
    SettingsPortability.resetAppearance(store)
    preferences.reload(from: store)
    #expect(preferences.readErrors.isEmpty)
  }

  @Test("a reload assigns what changed, and each change is written back under the web's keys")
  func reloadFollowsStore() throws {
    let store = try #require(UserDefaults(suiteName: "design-system-\(UUID())"))
    let preferences = ThemePreferences(defaults: store)
    store.set("dark", forKey: ThemePreferences.modeKey)
    store.set("light", forKey: ThemePreferences.terminalKey)
    store.set(#""nord""#, forKey: ThemePreferences.paletteKey)
    preferences.reload(from: store)
    #expect(preferences.mode == .dark)
    #expect(preferences.terminal == .light)
    #expect(preferences.paletteID == "nord")
    #expect(preferences.theme.id == "nord")
    #expect(preferences.themes.last?.id == "custom")
    preferences.paletteID = #"we"ird\"#
    #expect(store.string(forKey: ThemePreferences.paletteKey) == #""we\"ird\\""#)
    preferences.paletteID = OmnigentTheme.omni.id
    #expect(store.object(forKey: ThemePreferences.paletteKey) == nil)
  }

  @Test("a status leads with what needs the user, then what runs, then what failed")
  func statusPrecedence() {
    func label(
      _ status: SessionListStatus, readOnly: Bool = false, failure: String? = nil, pending: Int = 0
    ) -> String {
      StatusPresentation.session(
        status: status, isReadOnly: readOnly, failure: failure, pending: pending
      ).label
    }
    #expect(label(.idle, failure: "x", pending: 1) == "Needs you")
    #expect(label(.needsResponse) == "Needs you")
    #expect(label(.running, failure: "x") == "Running")
    #expect(label(.idle, readOnly: true, failure: "x") == "Needs attention")
    #expect(label(.idle, readOnly: true) == "Read only")
    #expect(label(.idle) == "Idle")
  }
}

@Suite("Use system accent")
@MainActor
struct SystemAccentPreferenceTests {
  @Test("off by default, stored as a Boolean, read back, and cleared by Reset")
  func storage() throws {
    let store = try #require(UserDefaults(suiteName: "system-accent-\(UUID())"))
    let key = ThemePreferences.systemAccentKey
    let preferences = ThemePreferences(defaults: store)
    #expect(!preferences.usesSystemAccent)
    #expect(store.object(forKey: key) == nil)
    preferences.usesSystemAccent = true
    #expect(store.object(forKey: key) as? Bool == true)
    #expect(ThemePreferences(defaults: store).usesSystemAccent)
    #expect(!SettingsPortability.exportableKeys.contains(key))
    SettingsPortability.resetAppearance(store)
    preferences.reload(from: store)
    #expect(!preferences.usesSystemAccent)
    #expect(preferences.readErrors.isEmpty)
  }

  @Test("a stored value that isn't a Boolean is reported and reads as off")
  func malformed() throws {
    let store = try #require(UserDefaults(suiteName: "system-accent-\(UUID())"))
    store.set("yes", forKey: ThemePreferences.systemAccentKey)
    let preferences = ThemePreferences(defaults: store)
    #expect(!preferences.usesSystemAccent)
    #expect(preferences.readErrors == [.malformed(key: ThemePreferences.systemAccentKey)])
  }

  @Test("the system accent replaces the theme's accent and selection, not its needs-you or links")
  func theme() {
    let theme = OmnigentTheme.omni.withSystemAccent()
    for (swapped, original) in [
      (theme.light, OmnigentTheme.omni.light), (theme.dark, OmnigentTheme.omni.dark),
    ] {
      #expect(swapped.accent == OmnigentTheme.systemAccent)
      #expect(swapped.selection != original.selection)
      #expect(swapped.brandAccent == original.brandAccent)
      #expect(swapped.link == original.link)
      #expect(swapped.canvas == original.canvas)
    }
  }
}

#if os(macOS)
  private func copyHost(in context: NativeViewContext) -> NSView {
    let copy = ContentAction("Copy", in: context) {
      context.copyWithConfirmation("the text", confirmation: "Link copied")
    }
    let menu = contentMenu("More", iconOnly: false, in: context) {
      [
        ConfirmedCopyButton(
          title: "Copy path", systemImage: "doc", text: "/tmp/a", confirmation: "Path copied"
        ).entry(in: context)
      ]
    }
    return NativeStack(views: [copy, menu])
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
      let root = NSView()
      let screen = OffscreenWindow(root, width: 400, height: 300)
      defer { screen.close() }
      let context = NativeViewContext(view: root)
      let title = NativeValue.local("Old title")
      let session = NativeValue<SessionSummary?>.local(
        SessionSummary(id: "chosen", title: title.value))
      try #require(context.sessionRenamePrompt(session, text: title, rename: nil))
      defer {
        if let sheet = screen.window.attachedSheet { screen.window.endSheet(sheet) }
      }
      let focused = await screen.waitUntil {
        guard let editor = screen.window.attachedSheet?.firstResponder as? NSTextView else {
          return false
        }
        return editor.string == "Old title"
          && editor.selectedRange() == NSRange(location: 0, length: 9)
      }
      try #require(focused)
      try screen.type("New")
      #expect(title.value == "New")
    }

    @Test("a banner shows its message and action; the action runs once and hides it")
    func bannerAction() throws {
      SystemSideEffects.reset()
      let banner = EditedValue<TransientBanner?>(
        TransientBanner(message: "Reply sent", actionTitle: "Open"))
      let log = log
      let screen = OffscreenWindow(
        NSView().transientBanner(banner.binding, in: .init()) { log.record("run \($0.message)") },
        width: 400, height: 200)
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
      let screen = OffscreenWindow(
        NSView().transientBanner(banner.binding, in: .init()), width: 400, height: 200)
      defer { screen.close() }
      #expect(try screen.shows("Done"))
      #expect(try !screen.shows("Open"))
    }

    @Test("a copy reaches the pasteboard and confirms when the window can show it")
    func copyConfirms() throws {
      SystemSideEffects.reset()
      let screen = OffscreenWindow(
        NativeViewContext().copyConfirmations(copyHost), width: 400, height: 200)
      defer { screen.close() }
      try screen.clickControl(at: 0)
      #expect(SystemSideEffects.pasteboard.string(forType: .string) == "the text")
      #expect(try screen.shows("Link copied"))
    }

    @Test("a menu's copy item does the same")
    func copyFromMenu() throws {
      SystemSideEffects.reset()
      let screen = OffscreenWindow(
        NativeViewContext().copyConfirmations(copyHost), width: 400, height: 200)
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
      let screen = OffscreenWindow(copyHost(in: .init()), width: 400, height: 200)
      defer { screen.close() }
      try screen.clickControl(at: 0)
      #expect(SystemSideEffects.pasteboard.string(forType: .string) == "the text")
      #expect(try !screen.shows("Link copied"))
    }

    @Test("a bounded scroll view is as tall as short content, and caps at its limit")
    func boundedScroll() throws {
      SystemSideEffects.reset()
      let short = OffscreenWindow(
        NativeStack(views: [boundedScrollView(SizedContent(NSView(), height: 30), maxHeight: 100)]),
        width: 200, height: 300)
      defer { short.close() }
      short.settle(0.05)
      let shortScroll = try #require(short.allViews.compactMap { $0 as? NSScrollView }.first)
      #expect(shortScroll.frame.height == 30)
      let tall = OffscreenWindow(
        NativeStack(views: [boundedScrollView(SizedContent(NSView(), height: 500), maxHeight: 100)]
        ), width: 200, height: 300)
      defer { tall.close() }
      tall.settle(0.05)
      let tallScroll = try #require(tall.allViews.compactMap { $0 as? NSScrollView }.first)
      #expect(tallScroll.frame.height == 100)
      #expect(tallScroll is InnerScrollView)
    }
  }

  @Suite("Appearance settings, clicked", .serialized)
  @MainActor
  struct DesignSystemThemeSettingsTests {
    private let store: UserDefaults

    init() throws {
      store = try #require(UserDefaults(suiteName: "theme-settings-\(UUID())"))
    }

    private func screen(_ preferences: ThemePreferences) -> OffscreenWindow<NSView> {
      settingsForm(store: store, height: 1_600, scheme: .dark) {
        ThemeSettingsView(preferences: preferences)
      }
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
      #expect(preferences.custom.darkTint == "#0000ff")
      #expect(preferences.custom.darkAccent == ThemeSettingsView.hex(base.dark.accent))
      #expect(preferences.custom.tint == ThemeSettingsView.hex(base.light.canvas ?? .white))
    }

    @Test("choosing a palette in its pop-up selects it, stores it and describes it")
    func choosePalette() async throws {
      let preferences = ThemePreferences(defaults: store)
      let other = try #require(OmnigentTheme.builtIn.last { $0.id != preferences.paletteID })
      let screen = screen(preferences)
      defer { screen.close() }
      let popUp = try #require(
        screen.allViews.compactMap { $0 as? NSPopUpButton }.first {
          $0.accessibilityIdentifier() == "settings.theme"
        })
      #expect(try screen.titles(inPopUp: popUp) == preferences.themes.map(\.name))
      try screen.choose(other.name, inPopUp: popUp)
      #expect(preferences.paletteID == other.id)
      #expect(ThemePreferences(defaults: store).paletteID == other.id)
      await screen.settleTasks()
      #expect(try screen.shows(other.blurb))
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
