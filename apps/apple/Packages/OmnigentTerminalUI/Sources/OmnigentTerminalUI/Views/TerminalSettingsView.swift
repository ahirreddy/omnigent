public import OmnigentPlatform

#if os(macOS)
  public import AppKit
  private typealias TerminalScroll = NSScrollView
  private typealias TerminalStepper = NSStepper
  private typealias TerminalSwitch = NSSwitch
  private typealias TerminalPickerBase = NSPopUpButton
  private typealias TerminalControl = NSControl
  private typealias ColorWell = NSColorWell
  private typealias TerminalButton = NSButton
#else
  public import UIKit
  private typealias TerminalScroll = UIScrollView
  private typealias TerminalStepper = UIStepper
  private typealias TerminalSwitch = UISwitch
  private typealias TerminalPickerBase = UIButton
  private typealias TerminalControl = UIControl
  private typealias ColorWell = UIColorWell
  private typealias TerminalButton = UIButton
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

// MARK: - Settings controls

private func makeTerminalButton(_ title: String, target: AnyObject, action: Selector)
  -> TerminalButton
{
  #if os(macOS)
    NSButton(title: title, target: target, action: action)
  #else
    let button = UIButton(type: .system)
    button.setTitle(title, for: .normal)
    button.addTarget(target, action: action, for: .touchUpInside)
    return button
  #endif
}

/// Both platforms use the same option order, selection and action.
private final class TerminalPicker: TerminalPickerBase {
  private var choices: [String] = []
  var changed: ((Int) -> Void)?

  func display(_ titles: [String], selection: Int) {
    guard titles.indices.contains(selection) else { return }
    let rebuild = choices != titles
    choices = titles
    #if os(macOS)
      if rebuild {
        let menu = NSMenu()
        for (index, title) in titles.enumerated() {
          let item = menu.addItem(
            withTitle: title, action: #selector(choose(_:)), keyEquivalent: "")
          item.tag = index
          item.target = self
        }
        self.menu = menu
        invalidateIntrinsicContentSize()
      }
      if rebuild || selection != indexOfSelectedItem {
        selectItem(at: selection)
        unsafe superview?.needsLayout = true
      }
    #else
      if !rebuild, configuration?.title == titles[selection] { return }
      var style = UIButton.Configuration.gray()
      style.title = titles[selection]
      style.titleLineBreakMode = .byWordWrapping
      style.image = UIImage(systemName: "chevron.up.chevron.down")
      style.imagePlacement = .trailing
      style.imagePadding = 8
      configuration = style
      accessibilityValue = titles[selection]
      showsMenuAsPrimaryAction = true
      menu = UIMenu(
        children: titles.enumerated().map { index, title in
          UIAction(title: title, state: index == selection ? .on : .off) { [weak self] _ in
            self?.changed?(index)
          }
        })
    #endif
  }

  #if os(macOS)
    @objc private func choose(_ sender: NSMenuItem) {
      guard isEnabled, choices.indices.contains(sender.tag) else { return }
      changed?(sender.tag)
    }
  #endif
}

/// A settings row that stacks the title and editor when they cannot fit side by side.
private final class TerminalSetting: NativeView {
  let caption: TerminalText
  let control: TerminalControl
  private let companion: TerminalPicker?
  private let identifierKey: String
  #if os(macOS)
    private var reveal: AppKitSettingsRow?
    override var isFlipped: Bool { true }
  #endif

  init(
    _ title: String, identifier: String, control: TerminalControl, companion: TerminalPicker? = nil
  ) {
    self.control = control
    self.companion = companion
    self.identifierKey = identifier
    caption = .terminalLabel(title)
    super.init(frame: .zero)
    addSubview(caption)
    if let companion { addSubview(companion) }
    addSubview(control)
    #if os(macOS)
      wantsLayer = true
      layer?.cornerRadius = 8
      caption.setAccessibilityElement(false)
      control.setAccessibilityIdentifier(identifier)
      control.setAccessibilityLabel(title)
      companion?.setAccessibilityLabel(title)
      companion?.setAccessibilityIdentifier(identifier + "-choices")
      reveal = AppKitSettingsRow(identifier, row: self, control: control)
    #else
      layer.cornerRadius = 8
      caption.isAccessibilityElement = false
      control.accessibilityIdentifier = identifier
      control.accessibilityLabel = title
      companion?.accessibilityLabel = title
      companion?.accessibilityIdentifier = identifier + "-choices"
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func update(_ context: NativeViewContext) {
    control.isEnabled = context.isEnabled
    companion?.isEnabled = context.isEnabled
    #if os(macOS)
      let color = reveal?.update(in: context) ?? .controlBackgroundColor
      effectiveAppearance.performAsCurrentDrawingAppearance {
        layer?.backgroundColor = color.cgColor
      }
    #else
      backgroundColor =
        context.markedSettingsRow?.anchor == identifierKey
        ? context.settingsMarkColor : .secondarySystemGroupedBackground
      if let request = context.requestedSettingsRow, request.anchor == identifierKey {
        Task { @MainActor [weak self] in
          guard let self, window != nil else { return }
          if let scroll = superview?.superview as? UIScrollView {
            scroll.scrollRectToVisible(convert(bounds, to: scroll), animated: false)
          }
          context.foundSettingsRow?.value = request
          unsafe UIAccessibility.post(notification: .layoutChanged, argument: control)
        }
      }
    #endif
  }

  #if os(macOS)
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      reveal?.revealIfMounted()
    }

    override func layout() {
      super.layout()
      _ = height(at: bounds.width, place: true)
    }
  #else
    override func layoutSubviews() {
      super.layoutSubviews()
      _ = height(at: bounds.width, place: true)
    }
  #endif

  func height(at width: CGFloat, place: Bool = false) -> CGFloat {
    let available = max(1, width - 24)
    var controlSize = control.intrinsicContentSize
    #if os(macOS)
      if let picker = control as? TerminalPicker {
        controlSize.width = max(controlSize.width, ceil(picker.attributedTitle.size().width) + 40)
      }
    #endif
    controlSize.width = min(available, max(1, controlSize.width))
    #if os(iOS)
      if let button = control as? UIButton {
        controlSize.height = max(
          44,
          button.sizeThatFits(
            CGSize(width: controlSize.width, height: .greatestFiniteMagnitude)
          ).height)
      }
    #endif
    var companionSize = companion?.intrinsicContentSize ?? .zero
    #if os(iOS)
      if companion != nil { companionSize.height = max(44, companionSize.height) }
    #endif
    companionSize.width = min(companionSize.width, max(0, available - controlSize.width - 8))
    let groupWidth = controlSize.width + (companion == nil ? 0 : companionSize.width + 8)
    let groupHeight = max(controlSize.height, companionSize.height)
    let stack = caption.intrinsicContentSize.width + groupWidth + 12 > available
    let labelWidth = stack ? available : max(1, available - groupWidth - 12)
    let labelHeight = caption.height(for: labelWidth)
    let body = stack ? labelHeight + 6 + groupHeight : max(labelHeight, groupHeight)
    if place {
      let rtl = NativeViewContext(view: self).isRightToLeft
      caption.frame = CGRect(
        x: rtl ? width - labelWidth - 12 : 12,
        y: stack ? 8 : (body - labelHeight) / 2 + 8, width: labelWidth, height: labelHeight)
      let leading = rtl == stack ? width - groupWidth - 12 : 12
      let center = stack ? labelHeight + 14 + groupHeight / 2 : body / 2 + 8
      companion?.frame = CGRect(
        origin: CGPoint(
          x: rtl ? leading + groupWidth - companionSize.width : leading,
          y: center - companionSize.height / 2), size: companionSize)
      control.frame = CGRect(
        origin: CGPoint(
          x: rtl ? leading : leading + groupWidth - controlSize.width,
          y: center - controlSize.height / 2), size: controlSize)
    }
    return ceil(body + 16)
  }
}

// MARK: - Palette editor

extension TerminalAppearance {
  private var usesP3: Bool { preset == .nord || preset == .ghostty }

  func color(for slot: TerminalColorSlot) -> NativeColor {
    let hex = colorHex(slot)
    guard let value = UInt32(hex.dropFirst(), radix: 16) else { return .clear }
    let red = CGFloat(value >> 16 & 255) / 255
    let green = CGFloat(value >> 8 & 255) / 255
    let blue = CGFloat(value & 255) / 255
    if usesP3 {
      return NativeColor(displayP3Red: red, green: green, blue: blue, alpha: 1)
    }
    #if os(macOS)
      return NSColor(srgbRed: red, green: green, blue: blue, alpha: 1)
    #else
      return UIColor(red: red, green: green, blue: blue, alpha: 1)
    #endif
  }

  func hex(for color: NativeColor) -> String? {
    let target = usesP3 ? CGColorSpace.displayP3 : CGColorSpace.sRGB
    guard let space = CGColorSpace(name: target),
      let components = color.cgColor.converted(to: space, intent: .defaultIntent, options: nil)?
        .components, components.count >= 3
    else { return nil }
    return "#"
      + components.prefix(3).map {
        let byte = Int((min(1, max(0, $0)) * 255).rounded())
        return (byte < 16 ? "0" : "") + String(byte, radix: 16)
      }.joined()
  }
}

/// Each well edits the matching Ghostty directive. The same slots drive the reset action.
private final class TerminalPaletteView: NativeView {
  private var wells: [TerminalColorSlot: ColorWell] = [:]
  private var labels: [TerminalColorSlot: TerminalText] = [:]
  private let ansi = TerminalText.terminalLabel("ANSI colors")
  private lazy var reset = makeTerminalButton(
    "Reset colors", target: self, action: #selector(resetColors))
  private static let roles: [TerminalColorSlot] = [
    .foreground, .background, .cursor, .cursorText, .selection, .selectionText,
  ]
  private var preferences: TerminalAppearance?
  private var wasEnabled = false
  var onChange: ((TerminalColorSlot, String) -> Void)?
  var onReset: (() -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    for slot in TerminalColorSlot.allCases {
      let well = ColorWell(frame: .zero)
      #if os(macOS)
        well.colorWellStyle = .minimal
        well.target = self
        well.action = #selector(changeColor(_:))
        well.isContinuous = false
        well.setAccessibilityLabel(slot.label)
      #else
        well.supportsAlpha = false
        well.title = slot.label
        well.accessibilityLabel = slot.label
        well.addTarget(self, action: #selector(changeColor(_:)), for: .valueChanged)
      #endif
      wells[slot] = well
      addSubview(well)
    }
    for slot in Self.roles {
      let caption = TerminalText.terminalLabel(slot.label)
      caption.font = .preferredFont(forTextStyle: .caption1)
      #if os(macOS)
        caption.alignment = .center
      #else
        caption.textAlignment = .center
      #endif
      labels[slot] = caption
      addSubview(caption)
    }
    ansi.font = .preferredFont(forTextStyle: .subheadline)
    addSubview(ansi)
    addSubview(reset)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func display(_ current: TerminalAppearance, enabled: Bool) {
    guard current != preferences || wasEnabled != enabled else { return }
    wasEnabled = enabled
    preferences = current
    for (slot, well) in wells {
      well.isEnabled = enabled
      let color = current.color(for: slot)
      #if os(macOS)
        if well.color != color { well.color = color }
        well.toolTip = "\(slot.label)  \(current.colorHex(slot))"
      #else
        if well.selectedColor != color { well.selectedColor = color }
        well.accessibilityValue = current.colorHex(slot)
      #endif
    }
    reset.isEnabled = enabled
  }

  @objc private func changeColor(_ sender: ColorWell) {
    guard sender.isEnabled, let slot = wells.first(where: { $0.value === sender })?.key else {
      return
    }
    #if os(macOS)
      let color = sender.color
    #else
      guard let color = sender.selectedColor else { return }
    #endif
    guard let preferences else { return }
    self.preferences = nil
    if let value = preferences.hex(for: color) {
      onChange?(slot, value)
    }
    if self.preferences == nil { display(preferences, enabled: true) }
  }

  @objc private func resetColors() { onReset?() }

  #if os(macOS)
    override var isFlipped: Bool { true }
    override func layout() {
      super.layout()
      _ = height(at: bounds.width, place: true)
    }
  #else
    override func layoutSubviews() {
      super.layoutSubviews()
      _ = height(at: bounds.width, place: true)
    }
  #endif

  func height(at width: CGFloat, place: Bool = false) -> CGFloat {
    #if os(macOS)
      let wellHeight: CGFloat = 26
    #else
      let wellHeight: CGFloat = 44
    #endif
    let gap: CGFloat = 6
    let longest = labels.values.map(\.intrinsicContentSize.width).max() ?? 75
    let columns = width >= (longest + gap) * 6 ? 6 : 3
    let stride = (width + gap) / CGFloat(columns)
    let columnWidth = max(1, stride - gap)
    let labelHeight = labels.values.map { $0.height(for: columnWidth) }.max() ?? 0
    let rowHeight = labelHeight + 3 + wellHeight + gap
    if place {
      for (index, slot) in Self.roles.enumerated() {
        let left = CGFloat(index % columns) * stride
        let top = CGFloat(index / columns) * rowHeight
        labels[slot]?.frame = CGRect(x: left, y: top, width: columnWidth, height: labelHeight)
        wells[slot]?.frame = CGRect(
          x: left, y: top + labelHeight + 3, width: columnWidth, height: wellHeight)
      }
    }
    var top = rowHeight * CGFloat(Self.roles.count / columns)
    let button = reset.intrinsicContentSize
    let line = max(button.height, wellHeight)
    if place {
      ansi.frame = CGRect(x: 0, y: top, width: max(1, width - button.width - gap), height: line)
      reset.frame = CGRect(x: width - button.width, y: top, width: button.width, height: line)
    }
    top += line + gap
    let ansiColumns = width + gap >= 8 * (wellHeight + gap) ? 8 : 4
    let ansiStride = (width + gap) / CGFloat(ansiColumns)
    if place {
      for index in 0..<16 {
        wells[.ansi(index)]?.frame = CGRect(
          x: CGFloat(index % ansiColumns) * ansiStride,
          y: top + CGFloat(index / ansiColumns) * (wellHeight + gap),
          width: max(1, ansiStride - gap), height: wellHeight)
      }
    }
    return top + CGFloat(16 / ansiColumns) * (wellHeight + gap)
  }
}

// MARK: - Config editor

/// Keep an invalid or unfinished draft out of both the running terminals and UserDefaults.
final class TerminalConfigEditor: NativeView {
  #if os(macOS)
    private let scroll = NSTextView.scrollableTextView()
    private var editor: NSTextView? { scroll.documentView as? NSTextView }
  #else
    private let editor = UITextView()
  #endif

  private lazy var apply = makeTerminalButton(
    "Apply", target: self, action: #selector(applyDraft))
  private lazy var revert = makeTerminalButton(
    "Revert", target: self, action: #selector(revertDraft))
  private var saved = ""
  private var enabled = true
  var onApply: ((String) -> Void)?
  var onDraftChanged: (() -> Void)?
  var isDirty: Bool { draft != saved }

  var draft: String {
    get {
      #if os(macOS)
        editor?.string ?? ""
      #else
        editor.text ?? ""
      #endif
    }
    set {
      guard draft != newValue else { return }
      #if os(macOS)
        editor?.string = newValue
      #else
        editor.text = newValue
      #endif
      changed()
    }
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    let name: Notification.Name
    #if os(macOS)
      scroll.borderType = .noBorder
      scroll.wantsLayer = true
      scroll.layer?.cornerRadius = 8
      scroll.layer?.masksToBounds = true
      scroll.layer?.borderWidth = 1
      scroll.layer?.borderColor = NSColor.separatorColor.cgColor
      editor?.textColor = .textColor
      editor?.isRichText = false
      editor?.importsGraphics = false
      editor?.isAutomaticQuoteSubstitutionEnabled = false
      editor?.isAutomaticDashSubstitutionEnabled = false
      editor?.isAutomaticTextReplacementEnabled = false
      editor?.isAutomaticSpellingCorrectionEnabled = false
      editor?.isContinuousSpellCheckingEnabled = false
      editor?.textContainerInset = NSSize(width: 7, height: 9)
      editor?.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
      editor?.setAccessibilityLabel("Ghostty configuration")
      editor?.setAccessibilityIdentifier("settings.terminal-config")
      name = NSText.didChangeNotification
      addSubview(scroll)
    #else
      editor.font = .monospacedSystemFont(ofSize: 14, weight: .regular)
      editor.layer.cornerRadius = 8
      editor.layer.borderWidth = 1
      editor.layer.borderColor = UIColor.separator.cgColor
      registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: Self, _) in
        view.editor.layer.borderColor =
          UIColor.separator.resolvedColor(with: view.traitCollection).cgColor
      }
      editor.backgroundColor = .secondarySystemGroupedBackground
      editor.autocapitalizationType = .none
      editor.autocorrectionType = .no
      editor.smartQuotesType = .no
      editor.smartDashesType = .no
      editor.spellCheckingType = .no
      editor.accessibilityLabel = "Ghostty configuration"
      editor.accessibilityIdentifier = "settings.terminal-config"
      name = UITextView.textDidChangeNotification
      addSubview(editor)
    #endif
    addSubview(apply)
    addSubview(revert)
    NotificationCenter.default.addObserver(
      self, selector: #selector(changed), name: name, object: editor)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func display(_ text: String, enabled: Bool) {
    let preserveDraft = isDirty
    saved = text
    self.enabled = enabled
    if !preserveDraft { draft = text }
    #if os(macOS)
      editor?.isEditable = enabled
    #else
      editor.isEditable = enabled
    #endif
    updateButtons()
  }

  @objc private func applyDraft() {
    guard enabled, isDirty else { return }
    onApply?(draft)
  }

  @objc private func revertDraft() { draft = saved }

  @objc private func changed() {
    updateButtons()
    onDraftChanged?()
  }

  private func updateButtons() {
    apply.isEnabled = enabled && isDirty
    revert.isEnabled = apply.isEnabled
  }

  #if os(macOS)
    override var isFlipped: Bool { true }
    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      effectiveAppearance.performAsCurrentDrawingAppearance {
        scroll.layer?.borderColor = NSColor.separatorColor.cgColor
      }
    }

    override func layout() {
      super.layout()
      arrange()
    }
  #else
    override func layoutSubviews() {
      super.layoutSubviews()
      arrange()
    }
  #endif

  var height: CGFloat { 156 + max(44, apply.intrinsicContentSize.height) }

  private func arrange() {
    let editorFrame = CGRect(x: 0, y: 0, width: bounds.width, height: 150)
    #if os(macOS)
      scroll.frame = editorFrame
    #else
      editor.frame = editorFrame
    #endif
    let width = min(bounds.width / 2 - 6, max(80, apply.intrinsicContentSize.width))
    apply.frame = CGRect(x: bounds.width - width, y: 156, width: width, height: height - 156)
    revert.frame = apply.frame.offsetBy(dx: -width - 8, dy: 0)
  }
}
