import Foundation
import OmnigentPlatform
import Testing

@testable import OmnigentUIComponents
@testable import OmnigentUITestSupport

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

@Suite("Themes")
struct ThemeTests {
  @Test("send labels keep readable contrast with every palette and custom accent")
  func accentLabelContrast() {
    var custom = CustomTheme.default.theme()
    custom.light.accent = .white
    custom.dark.accent = .black
    for theme in OmnigentTheme.builtIn + [custom] {
      for scheme in [InterfaceScheme.light, .dark] {
        var environment = NativeViewContext()
        environment.omnigentTheme = theme
        environment.colorScheme = scheme
        let accent = ThemeColor.accent.resolve(in: environment)
        let label = ThemeColor.onAccent.resolve(in: environment)
        let background = luminance(accent)
        let foreground = luminance(label)
        let ratio = (max(background, foreground) + 0.05) / (min(background, foreground) + 0.05)
        #expect(ratio >= 4.5, "\(theme.id), \(scheme): send label contrast \(ratio)")
      }
    }
  }

  @Test("theme surfaces remain opaque in both appearances")
  func accessibleSurfaces() {
    for theme in OmnigentTheme.builtIn + [CustomTheme.default.theme()] {
      for scheme in [InterfaceScheme.light, .dark] {
        var environment = NativeViewContext()
        environment.omnigentTheme = theme
        environment.colorScheme = scheme
        #expect(ThemeColor.surface.resolve(in: environment).components.opacity == 1)
        #expect(
          ThemeColor.codeSurface.resolve(in: environment).components.opacity == 1)
      }
    }
  }

  private func luminance(_ value: NativeColor) -> Double {
    let color = value.components
    let channels = [color.red, color.green, color.blue].map { value in
      value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }
    return zip(channels, [0.2126, 0.7152, 0.0722]).reduce(0) { $0 + $1.0 * $1.1 }
  }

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
    #expect(OmnigentTheme.graphite.dark.canvasGlow == false, "a flat canvas")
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
    // mix(#ffffff, #fffdff, 0.79 - 0.075) = #fffdff rounded per channel.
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

  #if os(macOS)
    @Test("switching the theme restyles a rendered card")
    func rendersPerTheme() throws {
      let card = DecisionCardView(card: PreviewData.codexCommand, respond: { _ in })
      let standard = try RenderSupport.render(width: 600, scheme: .light, layout: .regular) {
        card.makeView(in: $0.setting(\.omnigentTheme, .omni))
      }
      let sample = try RenderSupport.render(width: 600, scheme: .light, layout: .regular) {
        card.makeView(in: $0.setting(\.omnigentTheme, .dracula))
      }
      #expect(standard.image.tiffRepresentation != sample.image.tiffRepresentation)
      try RenderSupport.write(sample, name: "ui-theme-sample-light")
    }
  #endif
}
