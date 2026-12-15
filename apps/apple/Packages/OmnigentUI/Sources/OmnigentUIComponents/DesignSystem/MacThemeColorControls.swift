#if os(macOS)
  import AppKit
  import OmnigentPlatform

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
#endif
