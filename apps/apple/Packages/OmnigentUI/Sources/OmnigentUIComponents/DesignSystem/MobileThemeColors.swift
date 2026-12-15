#if os(iOS)
  import UIKit
  import OmnigentPlatform

  /// Retains the color wells and slider through live palette edits.
  final class MobileThemeColors: NativeSlot {
    private let theme: ThemeSettingsView
    private var context: NativeViewContext
    private let choices = UIButton(configuration: .plain())
    private let descriptionLabel: UILabel
    private let system = SettingsSwitchView(frame: .zero)
    private let accent = UIColorWell()
    private let tint = UIColorWell()
    private let contrast = UISlider()
    private let value = UILabel()
    private let translucent = SettingsSwitchView(frame: .zero)
    private var displayedPalette: String?
    private var menuThemes: [OmnigentTheme] = []

    init(_ theme: ThemeSettingsView, in context: NativeViewContext) {
      self.theme = theme
      self.context = context
      descriptionLabel = contentLabel("", font: context.font(.caption1), color: .secondaryText)
      super.init(frame: .zero)
      choices.showsMenuAsPrimaryAction = true
      choices.identify("settings.theme")
      choices.accessibilityLabel = "Theme palette"
      let caption = NativeStack(
        spacing: 2,
        views: [
          context.settingsCaption("Theme palette"), descriptionLabel,
        ])
      let rows = NativeStack(spacing: 14)
      rows.append(ContentPair(caption, choices))
      rows.append(system)
      for (label, well) in [("Accent", accent), ("Background tint", tint)] {
        well.supportsAlpha = false
        well.title = label
        well.accessibilityLabel = label
        well.addTarget(self, action: #selector(colorChanged(_:)), for: .valueChanged)
        rows.append(ContentPair(context.settingsCaption(label), well))
      }
      value.identify("settings.theme-contrast-value")
      value.font = .monospacedDigitSystemFont(
        ofSize: context.font(.body).pointSize, weight: .regular)
      value.adjustsFontForContentSizeCategory = true
      contrast.maximumValue = 100
      contrast.accessibilityLabel = "Theme contrast"
      contrast.addTarget(self, action: #selector(adjusted), for: .valueChanged)
      let slider = NativeStack(.horizontal, spacing: 8)
      slider.append(contrast, share: 1)
      slider.append(value)
      rows.append(
        ContentPair(
          context.settingsCaption(
            "Contrast",
            detail: "Separates text, borders, and surfaces."), SizedContent(slider, width: 208)))
      rows.append(translucent)
      content = rows
      update(in: context)
    }

    func update(in context: NativeViewContext) {
      let schemeChanged = self.context.colorScheme != context.colorScheme
      self.context = context
      let preferences = theme.preferences
      let palette = preferences.paletteID
      if schemeChanged || displayedPalette != palette || menuThemes != preferences.themes {
        displayedPalette = palette
        menuThemes = preferences.themes
        descriptionLabel.setContent(theme.paletteDescription)
        choices.configuration?.title = preferences.theme.name
        choices.configuration?.image = swatch(preferences.theme)
        choices.configuration?.imagePadding = 8
        choices.accessibilityValue = preferences.theme.name
        choices.menu = UIMenu(
          children: menuThemes.map { entry in
            UIAction(
              title: entry.name, image: swatch(entry), state: entry.id == palette ? .on : .off
            ) { [preferences] _ in
              preferences.paletteID = entry.id
            }
          })
      }
      system.apply(
        SettingsSwitchRow(
          title: "Use system accent",
          detail: """
            Controls and the main button follow your system's accent color instead of the theme's.
            """, identifier: "settings.system-accent",
          isOn: NativeValue.constant(preferences).usesSystemAccent), in: context)
      translucent.apply(
        SettingsSwitchRow(
          title: "Translucent sidebars",
          detail: "Lets the canvas show through the conversation and workspace rails.",
          identifier: "settings.translucent-sidebar",
          isOn: theme.customBinding(\.translucentSidebar)),
        in: context)
      for well in [accent, tint] {
        let color = theme.colorBinding(accent: well === accent, in: context.colorScheme).value
        if well.selectedColor != color { well.selectedColor = color }
      }
      let current = max(0, min(100, preferences.custom.contrast))
      if !contrast.isTracking { contrast.value = Float(current) }
      value.text = String(Int(current.rounded()))
      for control in [choices, accent, tint, contrast] as [UIControl] {
        control.isEnabled = context.isEnabled
      }
      invalidateMeasurement()
    }

    @objc private func colorChanged(_ sender: UIColorWell) {
      guard let color = sender.selectedColor else { return }
      theme.colorBinding(accent: sender === accent, in: context.colorScheme).value = color
    }

    @objc private func adjusted() {
      theme.customBinding(\.contrast).value = Double(contrast.value)
    }

    private func swatch(_ theme: OmnigentTheme) -> UIImage {
      let colors = ThemeSwatch(theme: theme).colors(in: context)
      return UIGraphicsImageRenderer(size: CGSize(width: 31, height: 9)).image { _ in
        for (index, color) in colors.enumerated() {
          let circle = UIBezierPath(
            ovalIn: CGRect(x: CGFloat(index) * 11 + 0.25, y: 0.25, width: 8.5, height: 8.5))
          color.setFill()
          circle.fill()
          UIColor.separator.setStroke()
          circle.lineWidth = 0.5
          circle.stroke()
        }
      }.withRenderingMode(.alwaysOriginal)
    }
  }
#endif
