public import OmnigentPlatform

#if os(macOS)
  public import AppKit
  private typealias TerminalControl = NSControl
  private typealias ColorWell = NSColorWell
#else
  public import UIKit
  private typealias TerminalControl = UIControl
  private typealias ColorWell = UIColorWell
#endif

/// Live settings shared by every attached terminal. The runtime validates changes before saving.
public final class TerminalSettingsView: NativeLayoutView {
  private final class FormContent: NativeLayoutView {
    var measure: ((CGFloat, Bool) -> CGFloat)?

    override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      let width = limit.width ?? 480
      return CGSize(width: width, height: measure?(width, false) ?? 0)
    }

    override func arrange(in rect: CGRect) {
      _ = measure?(rect.width, true)
    }
  }

  private let form = FormContent(frame: .zero)
  private lazy var scroll = NativeScrollPane(content: form)
  private let preset = NativeChoicePicker()
  private let palette = TerminalPaletteView(frame: .zero)
  private let overrides = TerminalConfigEditor(frame: .zero)
  private let size = NativeStepper(range: TerminalPreferences.fontSizes, step: 1)
  private let pointsMenu = NativeChoicePicker()
  private let font = NativeChoicePicker()
  private let history = NativeChoicePicker()
  private let blink = NativeToggle()
  private let clipboard = NativeChoicePicker()
  private let message = NativeLabel()
  private let runtimeSource: GhosttyRuntimeSource
  private var preferences: TerminalAppearance
  private var families: [String] = []
  private var context = NativeViewContext()
  private var settings: [TerminalSetting] = []
  private var startupWarning: String?
  private var errorMessage: String?
  private var fontTask: Task<Void, Never>?
  private var defaultsObservation: NativeDefaultsObservation?
  #if os(macOS)
    private let optionAsAlt = NativeToggle()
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
    form.measure = { [weak self] width, place in self?.arrangeForm(width, place: place) ?? 0 }
    addSubview(scroll)
    attachmentDidChange = { [weak self] attached in
      if attached { self?.loadFamilies() }
    }
    #if os(iOS)
      registerForTraitChanges([
        UITraitPreferredContentSizeCategory.self, UITraitUserInterfaceStyle.self,
      ]) { (view: Self, _) in
        view.refresh()
      }
    #endif
    installControls()
    refresh()
    defaultsObservation = NativeDefaultsObservation(.standard) { [weak self] in
      self?.refreshClipboard()
      self?.updatePalette()
    }
  }

  /// Applies settings search requests and any disabled state inherited from the host.
  public func update(in context: NativeViewContext) {
    self.context = context
    for row in settings { row.update(context) }
    font.isEnabled = context.isEnabled && !families.isEmpty
    overrides.display(preferences.customConfig, enabled: context.isEnabled)
    updatePalette()
  }

  /// The full form's height at the width available in a settings pane.
  public func sizeThatFits(width: CGFloat) -> CGSize {
    CGSize(width: width, height: arrangeForm(width, place: false))
  }

  public override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    sizeThatFits(width: limit.width ?? (bounds.width > 0 ? bounds.width : 480))
  }

  public override func arrange(in rect: CGRect) {
    scroll.place(in: rect)
  }

  #if os(macOS)
    public override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      update(in: context)
    }
  #endif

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
    form.addSubview(NativeLabel(text, font: .preferredFont(forTextStyle: .caption1), secondary: true))
  }

  private func heading(_ title: String) {
    let label = NativeLabel(title, font: .preferredFont(forTextStyle: .headline))
    label.isHeading = true
    form.addSubview(label)
  }

  private func add(
    _ label: String, _ identifier: String, _ control: TerminalControl,
    companion: NativeChoicePicker? = nil
  ) {
    let setting = TerminalSetting(
      label, identifier: identifier, control: control, companion: companion,
      revealRow: { [weak self] row in self?.scroll.reveal(row) })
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
    #else
      layoutIfNeeded()
    #endif
    scroll.reveal(message)
  }

  private func setChoices(_ picker: NativeChoicePicker, _ titles: [String], selection: Int) {
    guard titles.indices.contains(selection) else { return }
    if picker.items.map(\.title) != titles {
      picker.items = titles.enumerated().map { NativeMenuItem(title: $1, identifier: "\($0)") }
      picker.invalidateIntrinsicContentSize()
    }
    let target = "\(selection)"
    if picker.selectedID != target {
      picker.selectedID = target
      picker.requestLayout()
    }
    #if os(iOS)
      picker.configureAccessibility(value: titles[selection])
    #endif
  }

  private func refreshClipboard() {
    let policies = TerminalClipboardPolicy.allCases
    setChoices(
      clipboard, policies.map(\.title),
      selection: policies.firstIndex(of: TerminalClipboardPolicy.current()) ?? 0)
  }

  private func refresh() {
    let choices = TerminalPreset.allCases
    setChoices(
      preset, choices.map(\.label), selection: choices.firstIndex(of: preferences.preset) ?? 0)
    let points = "\(preferences.fontSize.formatted()) pt"
    let common: [Double] = [8, 9, 10, 11, 12, 13, 14, 15, 16, 18, 20, 22, 24, 28, 32, 36, 40, 48]
    let sizes = Set(common + [preferences.fontSize]).sorted()
    setChoices(
      pointsMenu, sizes.map { "\($0.formatted()) pt" },
      selection: sizes.firstIndex(of: preferences.fontSize) ?? 0)
    pointsMenu.onSelect = { [weak self] id in
      guard let index = Int(id), sizes.indices.contains(index) else { return }
      self?.edit { $0.fontSize = sizes[index] }
    }
    size.value = preferences.fontSize
    size.configureAccessibility(value: points)
    blink.isOn = preferences.cursorBlink
    #if os(macOS)
      optionAsAlt.isOn = preferences.optionAsAlt
    #endif
    if families.isEmpty {
      setChoices(
        font, [preferences.fontFamily ?? TerminalFonts.systemFamily ?? "Default"], selection: 0)
    } else {
      let system = "System (\(TerminalFonts.systemFamily ?? "Default"))"
      let index = preferences.fontFamily.flatMap { families.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
      setChoices(font, [system] + families, selection: index)
    }
    let scrollbacks = TerminalScrollback.allCases
    setChoices(
      history, scrollbacks.map(\.label),
      selection: scrollbacks.firstIndex(of: preferences.scrollback) ?? 0)
    refreshClipboard()
    let issue = errorMessage ?? startupWarning
    message.isHidden = issue == nil
    message.value = issue ?? ""
    update(in: context)
    form.invalidateMeasurement()
    invalidateMeasurement()
  }

  private func loadFamilies() {
    guard fontTask == nil else { return }
    fontTask = Task { @MainActor [weak self] in
      guard let self else { return }
      families = TerminalFonts.monospacedFamilies()
      refresh()
    }
  }

  private func configureActions() {
    preset.onSelect = { [weak self] id in
      guard let index = Int(id) else { return }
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
    size.onChange = { [weak self] value in self?.edit { $0.fontSize = value } }
    blink.onChange = { [weak self] on in self?.edit { $0.cursorBlink = on } }
    #if os(macOS)
      optionAsAlt.onChange = { [weak self] on in self?.edit { $0.optionAsAlt = on } }
    #endif
    font.onSelect = { [weak self] id in
      guard let self, let index = Int(id) else { return }
      let family = index == 0 ? nil : families[index - 1]
      edit { $0.fontFamily = family }
    }
    history.onSelect = { [weak self] id in
      guard let index = Int(id) else { return }
      self?.edit { $0.scrollback = TerminalScrollback.allCases[index] }
    }
    clipboard.onSelect = { [weak self] id in
      guard let index = Int(id) else { return }
      let policy = TerminalClipboardPolicy.allCases[index]
      UserDefaults.standard.set(policy.rawValue, forKey: TerminalClipboardPolicy.key)
      self?.refresh()
    }
  }

  private func arrangeForm(_ width: CGFloat, place: Bool) -> CGFloat {
    let column = max(1, width - 32)
    var top: CGFloat = 16
    for child in form.subviews where !child.isHidden {
      let height: CGFloat
      if let label = child as? NativeLabel {
        top += 8
        height = label.height(for: column)
      } else {
        height = child.contentSizeThatFits(width: column).height
      }
      if place { child.place(x: 16, y: top, width: column, height: height) }
      top += height + 6
    }
    return top + 10
  }
}

// MARK: - Settings row

/// A settings row that stacks the title and editor when they cannot fit side by side.
private final class TerminalSetting: NativeLayoutView {
  let caption: NativeLabel
  let control: TerminalControl
  private let companion: NativeChoicePicker?
  private let identifierKey: String
  private let revealRow: (NativeView) -> Void
  #if os(macOS)
    private var reveal: AppKitSettingsRow?
  #endif

  init(
    _ title: String, identifier: String, control: TerminalControl,
    companion: NativeChoicePicker? = nil, revealRow: @escaping (NativeView) -> Void
  ) {
    self.control = control
    self.companion = companion
    self.identifierKey = identifier
    self.revealRow = revealRow
    caption = NativeLabel(title, font: .preferredFont(forTextStyle: .body))
    super.init(frame: .zero)
    addSubview(caption)
    if let companion { addSubview(companion) }
    addSubview(control)
    setSurface(cornerRadius: 8)
    caption.configureAccessibility(isElement: false)
    control.identify(identifier, label: title)
    companion?.identify(identifier + "-choices", label: title)
    #if os(macOS)
      reveal = AppKitSettingsRow(identifier, row: self, control: control)
      attachmentDidChange = { [weak self] attached in
        if attached { self?.reveal?.revealIfMounted() }
      }
    #endif
  }

  func update(_ context: NativeViewContext) {
    control.isEnabled = context.isEnabled
    companion?.isEnabled = context.isEnabled
    #if os(macOS)
      let color = reveal?.update(in: context) ?? .surfaceFill
      setSurface(background: color, cornerRadius: 8)
    #else
      setSurface(
        background: context.markedSettingsRow?.anchor == identifierKey
          ? context.settingsMarkColor : .secondarySystemGroupedBackground, cornerRadius: 8)
      if let request = context.requestedSettingsRow, request.anchor == identifierKey {
        Task { @MainActor [weak self] in
          guard let self, self.isAttachedToWindow else { return }
          self.revealRow(self)
          context.foundSettingsRow?.value = request
          unsafe UIAccessibility.post(notification: .layoutChanged, argument: self.control)
        }
      }
    #endif
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? bounds.width
    return CGSize(width: width, height: layoutRow(at: width, place: false))
  }

  override func arrange(in rect: CGRect) {
    _ = layoutRow(at: rect.width, place: true)
  }

  private func layoutRow(at width: CGFloat, place: Bool) -> CGFloat {
    let available = max(1, width - 24)
    var controlSize = control.intrinsicContentSize
    #if os(macOS)
      if let picker = control as? NativeChoicePicker {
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
    let stack = caption.lineWidth + groupWidth + 12 > available
    let labelWidth = stack ? available : max(1, available - groupWidth - 12)
    let labelHeight = caption.height(for: labelWidth)
    let body = stack ? labelHeight + 6 + groupHeight : max(labelHeight, groupHeight)
    if place {
      let rtl = isLayoutRightToLeft
      caption.place(
        x: rtl ? width - labelWidth - 12 : 12,
        y: stack ? 8 : (body - labelHeight) / 2 + 8, width: labelWidth, height: labelHeight)
      let leading = rtl == stack ? width - groupWidth - 12 : 12
      let center = stack ? labelHeight + 14 + groupHeight / 2 : body / 2 + 8
      companion?.place(
        x: rtl ? leading + groupWidth - companionSize.width : leading,
        y: center - companionSize.height / 2, width: companionSize.width,
        height: companionSize.height)
      control.place(
        x: rtl ? leading : leading + groupWidth - controlSize.width,
        y: center - controlSize.height / 2, width: controlSize.width, height: controlSize.height)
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
private final class TerminalPaletteView: NativeLayoutView {
  private var wells: [TerminalColorSlot: ColorWell] = [:]
  private var labels: [TerminalColorSlot: NativeLabel] = [:]
  private let ansi = NativeLabel("ANSI colors", font: .preferredFont(forTextStyle: .subheadline))
  private let reset = NativeButton("Reset colors")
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
      well.configureAccessibility(label: slot.label)
      #if os(macOS)
        well.colorWellStyle = .minimal
        well.target = self
        well.action = #selector(changeColor(_:))
        well.isContinuous = false
      #else
        well.supportsAlpha = false
        well.title = slot.label
        well.addTarget(self, action: #selector(changeColor(_:)), for: .valueChanged)
      #endif
      wells[slot] = well
      addSubview(well)
    }
    for slot in Self.roles {
      let caption = NativeLabel(slot.label, font: .preferredFont(forTextStyle: .caption1))
      caption.align(.center)
      labels[slot] = caption
      addSubview(caption)
    }
    reset.onPress = { [weak self] in self?.onReset?() }
    addSubview(ansi)
    addSubview(reset)
  }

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
    if let value = preferences.hex(for: color) { onChange?(slot, value) }
    if self.preferences == nil { display(preferences, enabled: true) }
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? bounds.width
    return CGSize(width: width, height: layoutPalette(at: width, place: false))
  }

  override func arrange(in rect: CGRect) {
    _ = layoutPalette(at: rect.width, place: true)
  }

  private func layoutPalette(at width: CGFloat, place: Bool) -> CGFloat {
    #if os(macOS)
      let wellHeight: CGFloat = 26
    #else
      let wellHeight: CGFloat = 44
    #endif
    let gap: CGFloat = 6
    let longest = labels.values.map(\.lineWidth).max() ?? 75
    let columns = width >= (longest + gap) * 6 ? 6 : 3
    let stride = (width + gap) / CGFloat(columns)
    let columnWidth = max(1, stride - gap)
    let labelHeight = labels.values.map { $0.height(for: columnWidth) }.max() ?? 0
    let rowHeight = labelHeight + 3 + wellHeight + gap
    if place {
      for (index, slot) in Self.roles.enumerated() {
        let left = CGFloat(index % columns) * stride
        let top = CGFloat(index / columns) * rowHeight
        labels[slot]?.place(x: left, y: top, width: columnWidth, height: labelHeight)
        wells[slot]?.place(
          x: left, y: top + labelHeight + 3, width: columnWidth, height: wellHeight)
      }
    }
    var top = rowHeight * CGFloat(Self.roles.count / columns)
    let button = reset.contentSizeThatFits()
    let line = max(button.height, wellHeight)
    if place {
      ansi.place(x: 0, y: top, width: max(1, width - button.width - gap), height: line)
      reset.place(x: width - button.width, y: top, width: button.width, height: line)
    }
    top += line + gap
    let ansiColumns = width + gap >= 8 * (wellHeight + gap) ? 8 : 4
    let ansiStride = (width + gap) / CGFloat(ansiColumns)
    if place {
      for index in 0..<16 {
        wells[.ansi(index)]?.place(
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
final class TerminalConfigEditor: NativeLayoutView {
  #if os(macOS)
    private let scroll = NSTextView.scrollableTextView()
    private var editor: NSTextView? { scroll.documentView as? NSTextView }
    private var editorContainer: NativeView { scroll }
  #else
    private let editor = UITextView()
    private var editorContainer: NativeView { editor }
  #endif

  private let apply = NativeButton("Apply")
  private let revert = NativeButton("Revert")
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
      scroll.layer?.masksToBounds = true
      editor?.textColor = .textColor
      editor?.isRichText = false
      editor?.importsGraphics = false
      editor?.isAutomaticQuoteSubstitutionEnabled = false
      editor?.isAutomaticDashSubstitutionEnabled = false
      editor?.isAutomaticTextReplacementEnabled = false
      editor?.isAutomaticSpellingCorrectionEnabled = false
      editor?.isContinuousSpellCheckingEnabled = false
      editor?.textContainerInset = NSSize(width: 7, height: 9)
      editor?.font = .monospaced(size: 12)
      editor?.identify("settings.terminal-config", label: "Ghostty configuration")
      name = NSText.didChangeNotification
    #else
      editor.font = .monospaced(size: 14)
      editor.autocapitalizationType = .none
      editor.autocorrectionType = .no
      editor.smartQuotesType = .no
      editor.smartDashesType = .no
      editor.spellCheckingType = .no
      editor.identify("settings.terminal-config", label: "Ghostty configuration")
      registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: Self, _) in
        view.styleEditor()
      }
      name = UITextView.textDidChangeNotification
    #endif
    styleEditor()
    apply.onPress = { [weak self] in
      guard let self, self.enabled, self.isDirty else { return }
      self.onApply?(self.draft)
    }
    revert.onPress = { [weak self] in
      guard let self else { return }
      self.draft = self.saved
    }
    addSubview(editorContainer)
    addSubview(apply)
    addSubview(revert)
    NotificationCenter.default.addObserver(
      self, selector: #selector(changed), name: name, object: editor)
  }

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

  @objc private func changed() {
    updateButtons()
    onDraftChanged?()
  }

  private func updateButtons() {
    apply.isEnabled = enabled && isDirty
    revert.isEnabled = apply.isEnabled
  }

  private func styleEditor() {
    #if os(macOS)
      scroll.setSurface(border: .separator, borderWidth: 1, cornerRadius: 8)
    #else
      editor.setSurface(
        background: .secondarySystemGroupedBackground, border: .separator, borderWidth: 1,
        cornerRadius: 8)
    #endif
  }

  #if os(macOS)
    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      styleEditor()
    }
  #endif

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    CGSize(width: limit.width ?? bounds.width, height: 156 + max(44, apply.contentSizeThatFits().height))
  }

  override func arrange(in rect: CGRect) {
    editorContainer.place(x: 0, y: 0, width: rect.width, height: 150)
    let buttonHeight = max(44, apply.contentSizeThatFits().height)
    let width = min(rect.width / 2 - 6, max(80, apply.contentSizeThatFits().width))
    apply.place(x: rect.width - width, y: 156, width: width, height: buttonHeight)
    revert.place(x: apply.frame.minX - width - 8, y: 156, width: width, height: buttonHeight)
  }
}
