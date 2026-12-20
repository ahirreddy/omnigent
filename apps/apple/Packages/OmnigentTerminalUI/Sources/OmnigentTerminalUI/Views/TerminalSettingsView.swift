public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Live settings shared by every attached terminal. The runtime validates changes before saving.
public final class TerminalSettingsView: NativeView {
  private final class Form: NativeView {
    #if os(macOS)
      override var isFlipped: Bool { true }
    #endif
  }

  private let scroll = TerminalScroll()
  private let form = Form(frame: .zero)
  private let preset = TerminalPicker()
  private let palette = TerminalPaletteView(frame: .zero)
  private let overrides = TerminalConfigEditor(frame: .zero)
  private let size = TerminalStepper()
  private let pointsMenu = TerminalPicker()
  private let font = TerminalPicker()
  private let history = TerminalPicker()
  private let blink = TerminalSwitch()
  private let clipboard = TerminalPicker()
  private let message = TerminalText.terminalLabel()
  private let runtimeSource: GhosttyRuntimeSource
  private var preferences: TerminalAppearance
  private var families: [String] = []
  private var context = NativeViewContext()
  private var settings: [TerminalSetting] = []
  private var startupWarning: String?
  private var errorMessage: String?
  private var fontTask: Task<Void, Never>?
  #if os(macOS)
    private let optionAsAlt = TerminalSwitch()
  #endif

  /// Settings for the shared runtime's current appearance.
  public convenience init() {
    self.init(runtimeSource: GhosttyRuntime.shared)
  }

  init(runtimeSource: @escaping GhosttyRuntimeSource) {
    self.runtimeSource = runtimeSource
    do {
      let runtime = try runtimeSource()
      preferences = runtime.appearance
      if let skipped = runtime.skippedConfiguration {
        preferences.customConfig = skipped.text
        startupWarning = skipped.warning
      }
    } catch {
      preferences = TerminalPreferences.load(over: .system())
      errorMessage = error.description
    }
    super.init(frame: .zero)
    addSubview(scroll)
    #if os(macOS)
      scroll.drawsBackground = false
      scroll.hasVerticalScroller = true
      scroll.autohidesScrollers = true
      scroll.documentView = form
    #else
      scroll.addSubview(form)
      registerForTraitChanges([
        UITraitPreferredContentSizeCategory.self, UITraitUserInterfaceStyle.self,
      ]) { (view: Self, _) in
        view.refresh()
      }
    #endif
    installControls()
    refresh()
    NotificationCenter.default.addObserver(
      self, selector: #selector(defaultsChanged),
      name: UserDefaults.didChangeNotification, object: UserDefaults.standard)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  /// Applies settings search requests and any disabled state inherited from the host.
  public func update(in context: NativeViewContext) {
    self.context = context
    for row in settings { row.update(context) }
    font.isEnabled = context.isEnabled && !families.isEmpty
    overrides.display(preferences.customConfig, enabled: context.isEnabled)
    updatePalette()
  }

  private func installControls() {
    heading("Appearance")
    add("Preset", "settings.terminal-preset", preset)
    heading("Font")
    add("Size", "settings.terminal-font-size", size, companion: pointsMenu)
    add("Family", "settings.terminal-font-family", font)
    heading("Behavior")
    add("Scrollback", "settings.terminal-scrollback", history)
    #if os(macOS)
      add("Use Option as Alt", "settings.terminal-option-as-alt", optionAsAlt)
    #endif
    add("Blinking cursor", "settings.terminal-cursor-blink", blink)
    heading("Clipboard")
    add("Copying from terminals", "settings.terminal-clipboard", clipboard)
    note(
      "Allowing copying also lets terminal programs silently replace your clipboard with text or commands you didn\u{2019}t intend to paste."
    )
    heading("Colors")
    form.addSubview(palette)
    heading("Ghostty configuration")
    note(
      "Local overrides take precedence over the controls above. Enter one setting per line, such as font-size = 15. Apply or revert your draft to edit colors."
    )
    form.addSubview(overrides)
    message.textColor = .systemOrange
    form.addSubview(message)
    configureActions()
  }

  private func note(_ text: String) {
    let explanation = TerminalText.terminalLabel(text)
    explanation.font = .preferredFont(forTextStyle: .caption1)
    #if os(macOS)
      explanation.textColor = .secondaryLabelColor
    #else
      explanation.textColor = .secondaryLabel
    #endif
    form.addSubview(explanation)
  }

  private func heading(_ title: String) {
    let label = TerminalText.terminalLabel(title)
    label.font = .preferredFont(forTextStyle: .headline)
    #if os(macOS)
      label.setAccessibilityRole(.init(rawValue: "AXHeading"))
    #else
      label.accessibilityTraits.insert(.header)
    #endif
    form.addSubview(label)
  }

  private func add(
    _ label: String, _ identifier: String, _ control: TerminalControl,
    companion: TerminalPicker? = nil
  ) {
    let setting = TerminalSetting(
      label, identifier: identifier, control: control, companion: companion)
    settings.append(setting)
    form.addSubview(setting)
  }

  private func edit(_ change: (inout TerminalAppearance) -> Void) {
    var candidate = preferences
    change(&candidate)
    guard candidate != preferences else { return }
    do {
      let runtime = try runtimeSource()
      try runtime.update(appearance: TerminalPreferences.merge(candidate, into: runtime.appearance))
      TerminalPreferences.save(candidate)
      preferences = runtime.appearance
      startupWarning = nil
      errorMessage = nil
    } catch {
      errorMessage = error.description
      Task { @MainActor [weak self] in self?.revealError() }
    }
    refresh()
  }

  private func updatePalette() {
    var preview = preferences
    preview.colorScheme = TerminalThemeMode.current(in: self)
    palette.display(preview, enabled: context.isEnabled && !overrides.isDirty)
  }

  private func revealError() {
    guard !message.isHidden else { return }
    #if os(macOS)
      layoutSubtreeIfNeeded()
      message.scrollToVisible(message.bounds)
    #else
      layoutIfNeeded()
      scroll.scrollRectToVisible(message.convert(message.bounds, to: scroll), animated: false)
    #endif
  }

  @objc private nonisolated func defaultsChanged() {
    Task { @MainActor [weak self] in
      self?.refreshClipboard()
      self?.updatePalette()
    }
  }

  private func refreshClipboard() {
    let policies = TerminalClipboardPolicy.allCases
    clipboard.display(
      policies.map(\.title),
      selection: policies.firstIndex(of: TerminalClipboardPolicy.current()) ?? 0)
  }

  private func refresh() {
    let choices = TerminalPreset.allCases
    preset.display(choices.map(\.label), selection: choices.firstIndex(of: preferences.preset) ?? 0)
    let points = "\(preferences.fontSize.formatted()) pt"
    let common: [Double] = [8, 9, 10, 11, 12, 13, 14, 15, 16, 18, 20, 22, 24, 28, 32, 36, 40, 48]
    let sizes = Set(common + [preferences.fontSize]).sorted()
    pointsMenu.display(
      sizes.map { "\($0.formatted()) pt" },
      selection: sizes.firstIndex(of: preferences.fontSize) ?? 0)
    pointsMenu.changed = { [weak self] index in self?.edit { $0.fontSize = sizes[index] } }
    #if os(macOS)
      size.doubleValue = preferences.fontSize
      size.setAccessibilityValue(points)
      optionAsAlt.state = preferences.optionAsAlt ? .on : .off
      blink.state = preferences.cursorBlink ? .on : .off
    #else
      size.value = preferences.fontSize
      size.accessibilityValue = points
      blink.isOn = preferences.cursorBlink
    #endif
    if families.isEmpty {
      font.display(
        [preferences.fontFamily ?? TerminalFonts.systemFamily ?? "Default"], selection: 0)
    } else {
      let system = "System (\(TerminalFonts.systemFamily ?? "Default"))"
      let index = preferences.fontFamily.flatMap { families.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
      font.display([system] + families, selection: index)
    }
    let scrollbacks = TerminalScrollback.allCases
    history.display(
      scrollbacks.map(\.label), selection: scrollbacks.firstIndex(of: preferences.scrollback) ?? 0)
    refreshClipboard()
    let issue = errorMessage ?? startupWarning
    message.isHidden = issue == nil
    message.setTerminalText(issue ?? "")
    update(in: context)
    invalidateIntrinsicContentSize()
    #if os(macOS)
      needsLayout = true
    #else
      setNeedsLayout()
    #endif
  }

  private func loadFamilies() {
    guard fontTask == nil else { return }
    fontTask = Task { @MainActor [weak self] in
      guard let self else { return }
      families = TerminalFonts.monospacedFamilies()
      refresh()
    }
  }

  #if os(macOS)
    public override var isFlipped: Bool { true }

    public override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if unsafe window != nil { loadFamilies() }
    }

    public override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      update(in: context)
    }
  #else
    public override func didMoveToWindow() {
      super.didMoveToWindow()
      if window != nil { loadFamilies() }
    }
  #endif
}

extension TerminalSettingsView {
  private func configureStepper() {
    let sizes = TerminalPreferences.fontSizes
    #if os(macOS)
      size.minValue = sizes.lowerBound
      size.maxValue = sizes.upperBound
      size.increment = 1
      for control in [size, blink, optionAsAlt] as [NSControl] {
        control.target = self
        control.action = #selector(adjust)
      }
    #else
      size.minimumValue = sizes.lowerBound
      size.maximumValue = sizes.upperBound
      size.stepValue = 1
      for control in [size, blink] as [UIControl] {
        control.addTarget(self, action: #selector(adjust), for: .valueChanged)
      }
    #endif
  }

  private func configureActions() {
    preset.changed = { [weak self] index in
      self?.edit { $0.applyPreset(TerminalPreset.allCases[index]) }
    }
    palette.onChange = { [weak self] slot, hex in
      self?.edit { $0.setColorHex(hex, for: slot) }
    }
    palette.onReset = { [weak self] in
      self?.edit { appearance in
        for slot in TerminalColorSlot.allCases { appearance.setColorHex(nil, for: slot) }
      }
    }
    overrides.onDraftChanged = { [weak self] in
      guard let self else { return }
      updatePalette()
      if !overrides.isDirty, errorMessage != nil {
        errorMessage = nil
        refresh()
      }
    }
    overrides.onApply = { [weak self] draft in
      self?.edit { $0.customConfig = draft }
    }
    configureStepper()
    font.changed = { [weak self] index in
      guard let self else { return }
      let family = index == 0 ? nil : families[index - 1]
      edit { $0.fontFamily = family }
    }
    history.changed = { [weak self] index in
      self?.edit { $0.scrollback = TerminalScrollback.allCases[index] }
    }
    clipboard.changed = { [weak self] index in
      let policy = TerminalClipboardPolicy.allCases[index]
      UserDefaults.standard.set(policy.rawValue, forKey: TerminalClipboardPolicy.key)
      self?.refresh()
    }
  }

  @objc private func adjust() {
    edit {
      #if os(macOS)
        $0.fontSize = size.doubleValue
        $0.optionAsAlt = optionAsAlt.state == .on
        $0.cursorBlink = blink.state == .on
      #else
        $0.fontSize = size.value
        $0.cursorBlink = blink.isOn
      #endif
    }
  }

  public override var intrinsicContentSize: CGSize {
    sizeThatFits(width: bounds.width > 0 ? bounds.width : 480)
  }

  /// The full form's height at the width available in a settings pane.
  public func sizeThatFits(width: CGFloat) -> CGSize {
    CGSize(width: width, height: arrange(width, place: false))
  }

  #if os(macOS)
    public override func layout() {
      super.layout()
      scroll.frame = bounds
      let width = scroll.contentSize.width
      form.frame = CGRect(x: 0, y: 0, width: width, height: arrange(width, place: true))
    }
  #else
    public override func layoutSubviews() {
      super.layoutSubviews()
      scroll.frame = bounds
      let size = sizeThatFits(width: bounds.width)
      scroll.contentSize = size
      form.frame = CGRect(origin: .zero, size: size)
      _ = arrange(size.width, place: true)
    }
  #endif

  private func arrange(_ width: CGFloat, place: Bool) -> CGFloat {
    let column = max(1, width - 32)
    var top: CGFloat = 16
    for child in form.subviews where !child.isHidden {
      let height: CGFloat
      if let row = child as? TerminalSetting {
        height = row.height(at: column)
      } else if child === palette {
        height = palette.height(at: column)
      } else if child === overrides {
        height = overrides.height
      } else if let label = child as? TerminalText {
        top += 8
        height = label.height(for: column)
      } else {
        continue
      }
      if place { child.frame = CGRect(x: 16, y: top, width: column, height: height) }
      top += height + 6
    }
    return top + 10
  }
}
