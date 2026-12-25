import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

final class ThemeColorControlsView: NativeSlot {
  fileprivate let theme: ThemeSettingsView
  fileprivate var context: NativeViewContext
  private var locale: Locale?
  private let paletteTitle: NativeLabel
  private let descriptionLabel: NativeLabel
  private let accentTitle: NativeLabel
  private let tintTitle: NativeLabel
  private let contrastTitle: NativeLabel
  private let contrastDetail: NativeLabel
  private let contrastValue: NativeLabel
  fileprivate let system = SettingsSwitchView(frame: .zero)
  fileprivate let translucent = SettingsSwitchView(frame: .zero)

  #if os(macOS)
    fileprivate let palettePicker = MacThemeMenu(frame: .zero, pullsDown: false)
    fileprivate let accentWell = NSColorWell()
    fileprivate let tintWell = NSColorWell()
    fileprivate let contrastSlider = NSSlider(
      value: 0, minValue: 0, maxValue: 100, target: nil, action: nil)
    fileprivate let paletteRow: NativeSlot
    fileprivate lazy var reveal = AppKitSettingsRow(
      "settings.theme", row: paletteRow, control: palettePicker)
  #else
    fileprivate let palettePicker = UIButton(configuration: .plain())
    fileprivate let accentWell = UIColorWell()
    fileprivate let tintWell = UIColorWell()
    fileprivate let contrastSlider = UISlider()
    fileprivate var displayedPalette: String?
    fileprivate var menuThemes: [OmnigentTheme] = []
  #endif

  init(_ theme: ThemeSettingsView, in context: NativeViewContext) {
    self.theme = theme
    self.context = context
    let body = context.font(.body)
    let caption = context.font(.caption1)
    paletteTitle = NativeLabel("Theme palette", font: body)
    descriptionLabel = NativeLabel("", font: caption, secondary: true)
    accentTitle = NativeLabel("Accent", font: body)
    tintTitle = NativeLabel("Background tint", font: body)
    contrastTitle = NativeLabel("Contrast", font: body)
    contrastDetail = NativeLabel(
      "Separates text, borders, and surfaces.", font: caption, secondary: true)
    contrastValue = NativeLabel("", font: .monospacedDigit(size: body.pointSize), lines: 1)
    let palettePair = ContentPair(
      NativeStack(spacing: 2, views: [paletteTitle, descriptionLabel]), palettePicker)
    #if os(macOS)
      paletteRow = NativeSlot(content: palettePair)
    #endif
    super.init(frame: .zero)
    contrastValue.identify("settings.theme-contrast-value")
    palettePicker.configureAccessibility(id: "settings.theme", label: "Theme palette")
    contrastSlider.configureAccessibility(label: "Theme contrast")
    let firstRow = configurePlatformControls(palettePair: palettePair)
    let sliderStack = NativeStack(.horizontal, spacing: 8)
    sliderStack.append(contrastSlider, share: 1)
    sliderStack.append(contrastValue)
    let rowViews: [NativeView] = [
      firstRow, system, ContentPair(accentTitle, accentWell), ContentPair(tintTitle, tintWell),
      ContentPair(
        NativeStack(spacing: 2, views: [contrastTitle, contrastDetail]),
        SizedContent(sliderStack, width: 224)),
      translucent,
    ]
    let rows = NativeStack(spacing: 10)
    for (index, row) in rowViews.enumerated() {
      if index != 0 { rows.append(contentDivider(), fixed: 1) }
      rows.append(row)
    }
    content = rows
    update(in: context)
  }

  func update(in context: NativeViewContext) {
    let schemeChanged = self.context.colorScheme != context.colorScheme
    self.context = context
    let preferences = theme.preferences
    if locale != context.locale {
      locale = context.locale
      func localized(_ key: String.LocalizationValue) -> String {
        String(localized: key, locale: context.locale)
      }
      paletteTitle.value = localized("Theme palette")
      accentTitle.value = localized("Accent")
      tintTitle.value = localized("Background tint")
      contrastTitle.value = localized("Contrast")
      contrastDetail.value = localized("Separates text, borders, and surfaces.")
      palettePicker.configureAccessibility(label: paletteTitle.value)
      accentWell.configureAccessibility(label: accentTitle.value)
      tintWell.configureAccessibility(label: tintTitle.value)
      contrastSlider.configureAccessibility(
        label: localized("Theme contrast"), help: contrastDetail.value)
    }
    descriptionLabel.value = theme.paletteDescription
    contrastValue.align(context.isRightToLeft ? .left : .right)
    let current = max(0, min(100, preferences.custom.contrast))
    updatePlatformControls(
      preferences: preferences, contrast: current, schemeChanged: schemeChanged, in: context)
    contrastValue.value = String(Int(current.rounded()))
    system.apply(
      SettingsSwitchRow(
        title: "Use system accent",
        detail:
          "Controls and the main button follow your system's accent color instead of the theme's.",
        identifier: "settings.system-accent",
        isOn: NativeValue.constant(preferences).usesSystemAccent), in: context)
    translucent.apply(
      SettingsSwitchRow(
        title: "Translucent sidebars",
        detail: "Lets the canvas show through the conversation and workspace rails.",
        identifier: "settings.translucent-sidebar",
        isOn: theme.customBinding(\.translucentSidebar)), in: context)
    invalidateMeasurement()
  }
}

enum ThemeSwatch {
  static func image(for theme: OmnigentTheme, in context: NativeViewContext) -> NativeImage {
    let palette = theme.palette(for: context.colorScheme)
    let colors = [
      palette.accent, palette.brandAccent, palette.canvas ?? NativeColor(white: 0.5, alpha: 1),
    ]
    let swatches = context.isRightToLeft ? Array(colors.reversed()) : colors
    return renderSwatches { ctx in
      ctx.setLineWidth(0.5)
      for (index, color) in swatches.enumerated() {
        let rect = CGRect(x: CGFloat(index) * 11 + 0.25, y: 0.25, width: 8.5, height: 8.5)
        ctx.setFillColor(color.cgColor)
        ctx.fillEllipse(in: rect)
        ctx.setStrokeColor(NativeColor.separator.cgColor)
        ctx.strokeEllipse(in: rect)
      }
    }
  }
}

#if os(macOS)
  extension ThemeColorControlsView {
    fileprivate func configurePlatformControls(palettePair: NativeView) -> NativeView {
      system.toggle.controlSize = .mini
      translucent.toggle.controlSize = .mini
      for well in [accentWell, tintWell] {
        well.colorWellStyle = .minimal
        well.supportsAlpha = false
        well.target = self
        well.action = #selector(colorChanged(_:))
      }
      contrastSlider.target = self
      contrastSlider.action = #selector(contrastChanged)
      contrastSlider.isContinuous = true
      paletteRow.attachmentDidChange = { [weak self] attached in
        if attached { self?.reveal.revealIfMounted() }
      }
      return paletteRow
    }

    fileprivate func updatePlatformControls(
      preferences: ThemePreferences, contrast: Double, schemeChanged: Bool,
      in context: NativeViewContext
    ) {
      palettePicker.apply(
        theme: preferences.theme, choices: preferences.themes, selection: preferences.paletteID,
        in: context
      ) { [preferences] id in preferences.paletteID = id }
      paletteRow.setSurface(background: reveal.update(in: context), cornerRadius: 6)
      for well in [accentWell, tintWell] {
        let color = theme.colorBinding(accent: well === accentWell, in: context.colorScheme).value
          .resolved(in: context)
        if well.color != color { well.color = color }
      }
      if contrastSlider.doubleValue != contrast { contrastSlider.doubleValue = contrast }
      for control in [palettePicker as NSControl, accentWell, tintWell, contrastSlider]
      where control.isEnabled != context.isEnabled { control.isEnabled = context.isEnabled }
    }

    @objc private func colorChanged(_ well: NSColorWell) {
      theme.colorBinding(accent: well === accentWell, in: context.colorScheme).value = well.color
    }

    @objc private func contrastChanged() {
      theme.customBinding(\.contrast).value = contrastSlider.doubleValue
    }
  }

  extension ThemeSwatch {
    fileprivate static func renderSwatches(_ draw: @escaping (CGContext) -> Void) -> NativeImage {
      NSImage(size: NSSize(width: 31, height: 9), flipped: false) { _ in
        if let ctx = NSGraphicsContext.current?.cgContext { draw(ctx) }
        return true
      }
    }
  }

  private final class MacThemeMenu: NSPopUpButton {
    private var choices: [OmnigentTheme] = []
    private var selection = ""
    private var scheme: InterfaceScheme = .light
    private var rtl = false
    private var needsMenu = true
    private var onSelect: ((String) -> Void)?

    override init(frame buttonFrame: NSRect, pullsDown flag: Bool) {
      super.init(frame: buttonFrame, pullsDown: flag)
      lineBreakMode = .byTruncatingTail
      NotificationCenter.default.addObserver(
        self, selector: #selector(prepareMenu),
        name: NSPopUpButton.willPopUpNotification, object: self)
    }

    required init?(coder: NSCoder) { nil }

    func apply(
      theme: OmnigentTheme, choices: [OmnigentTheme], selection: String,
      in environment: NativeViewContext, onSelect: @escaping (String) -> Void
    ) {
      self.onSelect = onSelect
      guard
        self.choices != choices || self.selection != selection
          || scheme != environment.colorScheme || rtl != environment.isRightToLeft
      else { return }
      self.choices = choices
      self.selection = selection
      scheme = environment.colorScheme
      rtl = environment.isRightToLeft
      needsMenu = true
      menu?.removeAllItems()
      let current = option(theme)
      menu?.addItem(current)
      select(current)
    }

    @objc private func prepareMenu() {
      guard needsMenu else { return }
      let expanded = NSMenu()
      for choice in choices { expanded.addItem(option(choice)) }
      menu = expanded
      select(expanded.items.first { ($0.representedObject as? String) == selection })
      needsMenu = false
    }

    private func option(_ theme: OmnigentTheme) -> NSMenuItem {
      let item = NSMenuItem(title: theme.name, action: #selector(pick(_:)), keyEquivalent: "")
      item.target = self
      item.representedObject = theme.id
      var swatchContext = NativeViewContext()
      swatchContext.colorScheme = scheme
      swatchContext.isRightToLeft = rtl
      item.image = ThemeSwatch.image(for: theme, in: swatchContext)
      return item
    }

    @objc private func pick(_ item: NSMenuItem) {
      guard isEnabled, (menu?.index(of: item) ?? -1) >= 0,
        let id = item.representedObject as? String
      else { return }
      onSelect?(id)
    }
  }
#else
  extension ThemeColorControlsView {
    fileprivate func configurePlatformControls(palettePair: NativeView) -> NativeView {
      palettePicker.showsMenuAsPrimaryAction = true
      for (label, well) in [("Accent", accentWell), ("Background tint", tintWell)] {
        well.supportsAlpha = false
        well.title = label
        well.configureAccessibility(label: label)
        well.addTarget(self, action: #selector(colorChanged(_:)), for: .valueChanged)
      }
      contrastSlider.maximumValue = 100
      contrastSlider.addTarget(self, action: #selector(contrastChanged), for: .valueChanged)
      return palettePair
    }

    fileprivate func updatePlatformControls(
      preferences: ThemePreferences, contrast: Double, schemeChanged: Bool,
      in context: NativeViewContext
    ) {
      let palette = preferences.paletteID
      if schemeChanged || displayedPalette != palette || menuThemes != preferences.themes {
        displayedPalette = palette
        menuThemes = preferences.themes
        palettePicker.configuration?.title = preferences.theme.name
        palettePicker.configuration?.image = ThemeSwatch.image(for: preferences.theme, in: context)
        palettePicker.configuration?.imagePadding = 8
        palettePicker.configureAccessibility(value: preferences.theme.name)
        palettePicker.menu = UIMenu(
          children: menuThemes.map { entry in
            UIAction(
              title: entry.name, image: ThemeSwatch.image(for: entry, in: context),
              state: entry.id == palette ? .on : .off
            ) { [preferences] _ in preferences.paletteID = entry.id }
          })
      }
      for well in [accentWell, tintWell] {
        let color = theme.colorBinding(accent: well === accentWell, in: context.colorScheme).value
        if well.selectedColor != color { well.selectedColor = color }
      }
      if !contrastSlider.isTracking { contrastSlider.value = Float(contrast) }
      for control in [palettePicker, accentWell, tintWell, contrastSlider] as [UIControl] {
        control.isEnabled = context.isEnabled
      }
    }

    @objc private func colorChanged(_ well: UIColorWell) {
      guard let color = well.selectedColor else { return }
      theme.colorBinding(accent: well === accentWell, in: context.colorScheme).value = color
    }

    @objc private func contrastChanged() {
      theme.customBinding(\.contrast).value = Double(contrastSlider.value)
    }
  }

  extension ThemeSwatch {
    fileprivate static func renderSwatches(_ draw: (CGContext) -> Void) -> NativeImage {
      UIGraphicsImageRenderer(size: CGSize(width: 31, height: 9)).image { draw($0.cgContext) }
        .withRenderingMode(.alwaysOriginal)
    }
  }
#endif
