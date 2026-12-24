import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

#if os(macOS)
  struct MacThemeColorControls: NativeControlConfiguration {
    let theme: OmnigentTheme
    let choices: [OmnigentTheme]
    let description: String
    @NativeValue var selection: String
    @NativeValue var systemAccent: Bool
    @NativeValue var accent: NativeColor
    @NativeValue var tint: NativeColor
    @NativeValue var contrast: Double
    @NativeValue var translucent: Bool

    typealias Coordinator = Void
    typealias Control = Controls
    func makeControl(context: Context) -> Controls { Controls() }
    func refresh(_ view: Controls, context: Context) {
      view.apply(self, in: context.environment)
    }
    func measure(_ proposal: ControlSizeLimit, control nsView: Controls, context: Context)
      -> CGSize?
    {
      guard let width = proposal.width, width.isFinite else { return nil }
      return CGSize(width: width, height: nsView.height(at: width))
    }

    final class Controls: NSView {
      private let popup = MacThemeMenu(frame: .zero, pullsDown: false)
      private let useAccent = SettingsSwitchView(frame: .zero)
      private let accent = NSColorWell()
      private let tint = NSColorWell()
      private let slider = NSSlider(value: 0, minValue: 0, maxValue: 100, target: nil, action: nil)
      private let value = NSTextField(labelWithString: "")
      private let translucent = SettingsSwitchView(frame: .zero)
      private lazy var paletteRow = MacThemeSettingRow(control: popup)
      private lazy var accentRow = MacThemeSettingRow(control: accent)
      private lazy var tintRow = MacThemeSettingRow(control: tint)
      private lazy var contrastRow = MacThemeSettingRow(control: slider, trailing: value)
      private lazy var reveal = AppKitSettingsRow("settings.theme", row: paletteRow, control: popup)
      private var model: MacThemeColorControls?
      private var locale: Locale?
      private var rtl = false
      override var isFlipped: Bool { true }

      init() {
        super.init(frame: .zero)
        for view in [paletteRow, useAccent, accentRow, tintRow, contrastRow, translucent] {
          addSubview(view)
        }
        useAccent.toggle.controlSize = .mini
        translucent.toggle.controlSize = .mini
        popup.setAccessibilityIdentifier("settings.theme")
        popup.cell?.setAccessibilityIdentifier("settings.theme")
        for well in [accent, tint] {
          well.colorWellStyle = .minimal
          well.supportsAlpha = false
          well.target = self
          well.action = #selector(changeColor(_:))
        }
        slider.target = self
        slider.action = #selector(changeContrast)
        slider.isContinuous = true
        value.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        value.alignment = .right
        value.setAccessibilityIdentifier("settings.theme-contrast-value")
      }
      required init?(coder: NSCoder) { nil }

      func apply(_ next: MacThemeColorControls, in environment: NativeViewContext) {
        let nextRTL = environment.layoutDirection == .rightToLeft
        if locale != environment.locale || rtl != nextRTL || next.description != model?.description
        {
          locale = environment.locale
          rtl = nextRTL
          func localized(_ key: String.LocalizationValue) -> String {
            String(localized: key, locale: environment.locale)
          }
          paletteRow.label(localized("Theme palette"), detail: next.description, rtl: rtl)
          accentRow.label(localized("Accent"), rtl: rtl)
          tintRow.label(localized("Background tint"), rtl: rtl)
          contrastRow.label(
            localized("Contrast"), detail: localized("Separates text, borders, and surfaces."),
            rtl: rtl)
          slider.setAccessibilityLabel(localized("Theme contrast"))
          slider.cell?.setAccessibilityLabel(localized("Theme contrast"))
          needsLayout = true
          invalidateIntrinsicContentSize()
        }
        model = next
        popup.apply(next, in: environment)
        let fill = reveal.update(in: environment)
        paletteRow.highlight = fill
        useAccent.apply(
          SettingsSwitchRow(
            title: "Use system accent",
            detail:
              "Controls and the main button follow your system's accent color instead of the theme's.",
            identifier: "settings.system-accent", isOn: next.$systemAccent), in: environment)
        translucent.apply(
          SettingsSwitchRow(
            title: "Translucent sidebars",
            detail: "Lets the canvas show through the conversation and workspace rails.",
            identifier: "settings.translucent-sidebar", isOn: next.$translucent), in: environment)
        for (well, color) in [(accent, next.accent), (tint, next.tint)] {
          let resolved = color.resolved(in: environment)
          if well.color != resolved { well.color = resolved }
        }
        let contrast = max(0, min(100, next.contrast))
        if slider.doubleValue != contrast { slider.doubleValue = contrast }
        let text = String(Int(contrast.rounded()))
        if value.stringValue != text { value.stringValue = text }
        for control in [popup as NSControl, accent, tint, slider]
        where control.isEnabled != environment.isEnabled {
          control.isEnabled = environment.isEnabled
        }
      }

      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        reveal.revealIfMounted()
      }
      @objc private func changeColor(_ well: NSColorWell) {
        if well === accent {
          model?.accent = well.color
        } else {
          model?.tint = well.color
        }
      }
      @objc private func changeContrast() { model?.contrast = slider.doubleValue }

      func height(at width: CGFloat, place: Bool = false) -> CGFloat {
        let rows: [(NSView, CGFloat)] = [
          (paletteRow, paletteRow.height(at: width)), (useAccent, useAccent.size(at: width).height),
          (accentRow, accentRow.height(at: width)), (tintRow, tintRow.height(at: width)),
          (contrastRow, contrastRow.height(at: width)),
          (translucent, translucent.size(at: width).height),
        ]
        var top: CGFloat = 0
        for (view, height) in rows {
          if place { view.frame = CGRect(x: 0, y: top, width: width, height: height) }
          top += height + 21
        }
        return top - 21
      }
      override func layout() {
        super.layout()
        _ = height(at: bounds.width, place: true)
      }
      override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.withAlphaComponent(0.15).setFill()
        for view in [paletteRow, useAccent, accentRow, tintRow, contrastRow] {
          CGRect(x: 0, y: view.frame.maxY + 10, width: bounds.width, height: 1).fill()
        }
      }
    }
  }

  final class MacThemeMenu: NSPopUpButton {
    private var choices: [OmnigentTheme] = []
    private var selection = ""
    private var scheme: InterfaceScheme = .light
    private var rtl = false
    private var needsMenu = true
    private var choose: NativeValue<String>?

    override init(frame buttonFrame: NSRect, pullsDown flag: Bool) {
      super.init(frame: buttonFrame, pullsDown: flag)
      lineBreakMode = .byTruncatingTail
      NotificationCenter.default.addObserver(
        self, selector: #selector(prepareMenu),
        name: NSPopUpButton.willPopUpNotification, object: self)
    }

    required init?(coder: NSCoder) { nil }

    func apply(_ model: MacThemeColorControls, in environment: NativeViewContext) {
      choose = model.$selection
      let newRTL = environment.layoutDirection == .rightToLeft
      guard
        choices != model.choices || selection != model.selection
          || scheme != environment.colorScheme || rtl != newRTL
      else { return }
      choices = model.choices
      selection = model.selection
      scheme = environment.colorScheme
      rtl = newRTL
      needsMenu = true
      menu?.removeAllItems()
      let current = option(model.theme)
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
      let palette = theme.palette(for: scheme)
      let colors = [
        palette.accent, palette.brandAccent, palette.canvas ?? NativeColor(white: 0.5, alpha: 1),
      ]
      let swatches = rtl ? Array(colors.reversed()) : colors
      item.image = NSImage(size: NSSize(width: 31, height: 9), flipped: false) { _ in
        for (index, color) in swatches.enumerated() {
          let rect = NSRect(x: CGFloat(index) * 11 + 0.25, y: 0.25, width: 8.5, height: 8.5)
          let circle = NSBezierPath(ovalIn: rect)
          color.setFill()
          circle.fill()
          NSColor.separatorColor.setStroke()
          circle.lineWidth = 0.5
          circle.stroke()
        }
        return true
      }
      return item
    }

    @objc private func pick(_ item: NSMenuItem) {
      guard isEnabled, (menu?.index(of: item) ?? -1) >= 0,
        let id = item.representedObject as? String
      else { return }
      choose?.wrappedValue = id
    }
  }

  /// A grouped settings row with a wrapping explanation and a trailing system control.
  final class MacThemeSettingRow: NSView {
    private let caption = NSTextField(wrappingLabelWithString: "")
    private let control: NSControl
    private let trailing: NSTextField?
    private var rtl = false
    private var measurement: (width: CGFloat, height: CGFloat)?
    var highlight: NSColor? {
      didSet { if highlight != oldValue { needsDisplay = true } }
    }
    override var isFlipped: Bool { true }

    init(control: NSControl, trailing: NSTextField? = nil) {
      self.control = control
      self.trailing = trailing
      super.init(frame: .zero)
      addSubview(caption)
      addSubview(control)
      if let trailing { addSubview(trailing) }
      caption.setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { nil }

    func label(_ title: String, detail: String? = nil, rtl: Bool) {
      self.rtl = rtl
      let style = NSMutableParagraphStyle()
      style.alignment = rtl ? .right : .left
      style.lineBreakMode = .byWordWrapping
      let text = NSMutableAttributedString(
        string: title,
        attributes: [
          .font: NSFont.preferredFont(forTextStyle: .body), .foregroundColor: NSColor.labelColor,
          .paragraphStyle: style,
        ])
      if let detail {
        text.append(
          NSAttributedString(
            string: "\n" + detail,
            attributes: [
              .font: NSFont.preferredFont(forTextStyle: .subheadline),
              .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: style,
            ]))
      }
      caption.attributedStringValue = text
      control.setAccessibilityLabel(title)
      control.cell?.setAccessibilityLabel(title)
      control.setAccessibilityHelp(detail)
      control.cell?.setAccessibilityHelp(detail)
      measurement = nil
      needsLayout = true
    }

    private func controlWidth(at width: CGFloat) -> CGFloat {
      let preferred = trailing != nil ? 236 : max(32, control.intrinsicContentSize.width)
      return min(max(0, width * 0.5), preferred)
    }

    func height(at width: CGFloat) -> CGFloat {
      let textWidth = max(1, width - controlWidth(at: width) - 12)
      if let measurement, measurement.width == textWidth { return measurement.height }
      let limit = CGRect(x: 0, y: 0, width: textWidth, height: .greatestFiniteMagnitude)
      let textHeight = caption.cell?.cellSize(forBounds: limit).height ?? 0
      let height = ceil(max(20, control.intrinsicContentSize.height, textHeight))
      measurement = (textWidth, height)
      return height
    }

    override func layout() {
      super.layout()
      let width = bounds.width
      let group = controlWidth(at: width)
      let valueWidth = trailing == nil ? 0 : min(36, group)
      let controlHeight = min(bounds.height, max(18, control.intrinsicContentSize.height))
      let captionWidth = max(0, width - group - 12)
      let captionHeight = min(
        bounds.height,
        ceil(
          caption.cell?.cellSize(
            forBounds:
              CGRect(x: 0, y: 0, width: max(1, captionWidth), height: .greatestFiniteMagnitude)
          ).height ?? 0))
      caption.frame = CGRect(
        x: rtl ? width - captionWidth : 0, y: floor((bounds.height - captionHeight) / 2),
        width: captionWidth, height: captionHeight)
      control.frame = CGRect(
        x: rtl ? valueWidth : width - group, y: floor((bounds.height - controlHeight) / 2),
        width: group - valueWidth, height: controlHeight)
      if let trailing {
        let valueHeight = trailing.intrinsicContentSize.height
        trailing.alignment = rtl ? .left : .right
        trailing.frame = CGRect(
          x: rtl ? 0 : width - valueWidth, y: floor((bounds.height - valueHeight) / 2),
          width: max(0, valueWidth - 4), height: valueHeight)
      }
    }

    override func draw(_ dirtyRect: NSRect) {
      super.draw(dirtyRect)
      if let highlight {
        highlight.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
      }
    }
  }
#endif

#if os(iOS)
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
