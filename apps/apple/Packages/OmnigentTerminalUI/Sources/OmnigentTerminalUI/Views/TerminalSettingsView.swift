public import OmnigentPlatform

#if os(macOS)
  public import AppKit
  private typealias ColorWell = NSColorWell
#else
  public import UIKit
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
    override func arrange(in rect: CGRect) { _ = measure?(rect.width, true) }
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
  private let smoothScroll = NativeToggle()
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
  public convenience init() { self.init(runtimeSource: GhosttyRuntime.shared) }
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
    attachmentDidChange = { [weak self] in if $0 { self?.loadFamilies() } }
    onAppearanceChange { [weak self] in self?.refresh() }
    installControls()
    refresh()
    defaultsObservation = NativeDefaultsObservation(.standard) { [weak self] in
      self?.refreshExternalDefaults()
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
  /// Preferred size for the settings form.
  public override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    sizeThatFits(width: limit.width ?? (bounds.width > 0 ? bounds.width : 480))
  }
  /// Lays out the scrollable settings form.
  public override func arrange(in rect: CGRect) { scroll.place(in: rect) }
  private func installControls() {
    heading("Appearance")
    add("Preset", "preset", preset)
    heading("Font")
    add("Size", "font-size", size, companion: pointsMenu)
    add("Family", "font-family", font)
    heading("Behavior")
    add("Scrollback", "scrollback", history)
    #if os(macOS)
      add("Use Option as Alt", "option-as-alt", optionAsAlt)
    #endif
    add("Blinking cursor", "cursor-blink", blink)
    add("Smooth scrolling", "smooth-scrolling", smoothScroll)
    heading("Clipboard")
    add("Copying from terminals", "clipboard", clipboard)
    note(
      "Allowing copying also lets terminal programs silently replace your clipboard with text "
        + "or commands you didn\u{2019}t intend to paste.")
    heading("Colors")
    form.addSubview(palette)
    heading("Ghostty configuration")
    note(
      "Local overrides take precedence over the controls above. Enter one setting per line, "
        + "such as font-size = 15. Apply or revert your draft to edit colors.")
    message.textColor = .systemOrange
    for view in [overrides, message] as [NativeView] { form.addSubview(view) }
    configureActions()
  }
  private func note(_ text: String) {
    form.addSubview(
      NativeLabel(text, font: .preferredFont(forTextStyle: .caption1), secondary: true))
  }
  private func heading(_ title: String) {
    let label = NativeLabel(title, font: .preferredFont(forTextStyle: .headline))
    label.isHeading = true
    form.addSubview(label)
  }
  private func add(
    _ label: String, _ suffix: String, _ control: NativeControl,
    companion: NativeChoicePicker? = nil
  ) {
    let row = TerminalSetting(
      label, id: "settings.terminal-\(suffix)", control: control, companion: companion
    ) { [weak self] in self?.scroll.reveal($0) }
    settings.append(row)
    form.addSubview(row)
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
      Task { @MainActor [weak self] in
        guard let self, !self.message.isHidden else { return }
        self.layoutNow()
        self.scroll.reveal(self.message)
      }
    }
    refresh()
  }
  private func updatePalette() {
    var preview = preferences
    preview.colorScheme = TerminalThemeMode.current(in: self)
    palette.display(preview, enabled: context.isEnabled && !overrides.isDirty)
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
  private func setCase<Choice: CaseIterable & Equatable>(
    _ picker: NativeChoicePicker, _ current: Choice, title: (Choice) -> String
  ) {
    let all = Array(Choice.allCases)
    setChoices(picker, all.map(title), selection: all.firstIndex(of: current) ?? 0)
  }
  private func refreshExternalDefaults() {
    refreshClipboard()
    updatePalette()
    let storedSmooth = TerminalPreferences.smoothScrollingEnabled()
    if preferences.smoothScrolling != storedSmooth {
      preferences.smoothScrolling = storedSmooth
      smoothScroll.isOn = storedSmooth
    }
  }
  private func refreshClipboard() {
    setCase(clipboard, TerminalClipboardPolicy.current(), title: \.title)
  }
  private func refresh() {
    setCase(preset, preferences.preset, title: \.label)
    let common: [Double] = [8, 9, 10, 11, 12, 13, 14, 15, 16, 18, 20, 22, 24, 28, 32, 36, 40, 48]
    let sizes = Set(common + [preferences.fontSize]).sorted()
    setChoices(
      pointsMenu, sizes.map { "\($0.formatted()) pt" },
      selection: sizes.firstIndex(of: preferences.fontSize) ?? 0)
    pointsMenu.onSelect = { [weak self] id in
      if let idx = Int(id), sizes.indices.contains(idx) { self?.edit { $0.fontSize = sizes[idx] } }
    }
    size.value = preferences.fontSize
    size.configureAccessibility(value: "\(preferences.fontSize.formatted()) pt")
    blink.isOn = preferences.cursorBlink
    smoothScroll.isOn = preferences.smoothScrolling
    #if os(macOS)
      optionAsAlt.isOn = preferences.optionAsAlt
    #endif
    let fallback = TerminalFonts.systemFamily ?? "Default"
    let titles =
      families.isEmpty ? [preferences.fontFamily ?? fallback] : ["System (\(fallback))"] + families
    let fontIdx =
      families.isEmpty
      ? 0 : (preferences.fontFamily.flatMap(families.firstIndex(of:)).map { $0 + 1 } ?? 0)
    setChoices(font, titles, selection: fontIdx)
    setCase(history, preferences.scrollback, title: \.label)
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
  private func bindCase<Choice: CaseIterable & Sendable>(
    _ picker: NativeChoicePicker, _ action: @escaping @MainActor (Choice) -> Void
  ) {
    let all = Array(Choice.allCases)
    picker.onSelect = { id in if let idx = Int(id), all.indices.contains(idx) { action(all[idx]) } }
  }
  private func bindEdit<Value>(
    _ change: @escaping @MainActor (inout TerminalAppearance, Value) -> Void
  ) -> @MainActor (Value) -> Void { { [weak self] value in self?.edit { change(&$0, value) } } }
  private func configureActions() {
    bindCase(preset, bindEdit { $0.applyPreset($1) })
    palette.onChange = { [weak self] slot, hex in self?.edit { $0.setColorHex(hex, for: slot) } }
    palette.onReset = { [weak self] in
      self?.edit { app in
        for slot in TerminalColorSlot.allCases { app.setColorHex(nil, for: slot) }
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
    overrides.onApply = bindEdit { $0.customConfig = $1 }
    size.onChange = bindEdit { $0.fontSize = $1 }
    blink.onChange = bindEdit { $0.cursorBlink = $1 }
    smoothScroll.onChange = bindEdit { $0.smoothScrolling = $1 }
    #if os(macOS)
      optionAsAlt.onChange = bindEdit { $0.optionAsAlt = $1 }
    #endif
    font.onSelect = { [weak self] id in
      if let self, let idx = Int(id) {
        edit { $0.fontFamily = idx == 0 ? nil : self.families[idx - 1] }
      }
    }
    bindCase(history, bindEdit { $0.scrollback = $1 })
    bindCase(clipboard) { [weak self] (policy: TerminalClipboardPolicy) in
      UserDefaults.standard.set(policy.rawValue, forKey: TerminalClipboardPolicy.key)
      self?.refresh()
    }
  }
  private func arrangeForm(_ width: CGFloat, place: Bool) -> CGFloat {
    let column = max(1, width - 32)
    var top: CGFloat = 16
    for child in form.subviews where !child.isHidden {
      let label = child as? NativeLabel
      if label != nil { top += 8 }
      let height = label?.height(for: column) ?? child.contentSizeThatFits(width: column).height
      if place { child.place(x: 16, y: top, width: column, height: height) }
      top += height + 6
    }
    return top + 10
  }
}

private final class TerminalSetting: NativeLayoutView {
  let caption: NativeLabel
  let control: NativeControl
  private let companion: NativeChoicePicker?
  private var reveal: NativeSettingsRowReveal?
  init(
    _ title: String, id: String, control: NativeControl, companion: NativeChoicePicker? = nil,
    revealRow: @escaping (NativeView) -> Void
  ) {
    self.control = control
    self.companion = companion
    caption = NativeLabel(title, font: .preferredFont(forTextStyle: .body))
    super.init(frame: .zero)
    for view in [caption, companion, control].compactMap(\.self) { addSubview(view) }
    setSurface(cornerRadius: 8)
    caption.configureAccessibility(isElement: false)
    control.identify(id, label: title)
    companion?.identify(id + "-choices", label: title)
    reveal = NativeSettingsRowReveal(id, row: self, control: control, reveal: revealRow)
    attachmentDidChange = { [weak self] in if $0 { self?.reveal?.revealIfMounted() } }
  }
  func update(_ context: NativeViewContext) {
    control.isEnabled = context.isEnabled
    companion?.isEnabled = context.isEnabled
    setSurface(background: reveal?.update(in: context) ?? .groupedSurfaceFill, cornerRadius: 8)
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? bounds.width
    return CGSize(width: width, height: layoutRow(at: width, place: false))
  }
  override func arrange(in rect: CGRect) { _ = layoutRow(at: rect.width, place: true) }
  private func layoutRow(at width: CGFloat, place: Bool) -> CGFloat {
    let available = max(1, width - 24)
    var ctlSize = control.intrinsicContentSize
    #if os(macOS)
      if let picker = control as? NativeChoicePicker {
        ctlSize.width = max(ctlSize.width, ceil(picker.attributedTitle.size().width) + 40)
      }
    #endif
    ctlSize.width = min(available, max(1, ctlSize.width))
    var compSize = companion?.intrinsicContentSize ?? .zero
    #if os(iOS)
      if let button = control as? UIButton {
        let box = CGSize(width: ctlSize.width, height: .greatestFiniteMagnitude)
        ctlSize.height = max(44, button.sizeThatFits(box).height)
      }
      if companion != nil { compSize.height = max(44, compSize.height) }
    #endif
    compSize.width = min(compSize.width, max(0, available - ctlSize.width - 8))
    let groupW = ctlSize.width + (companion == nil ? 0 : compSize.width + 8)
    let groupH = max(ctlSize.height, compSize.height)
    let stack = caption.lineWidth + groupW + 12 > available
    let labelW = stack ? available : max(1, available - groupW - 12)
    let labelH = caption.height(for: labelW)
    let body = stack ? labelH + 6 + groupH : max(labelH, groupH)
    if place {
      let rtl = isLayoutRightToLeft
      let capY = stack ? 8 : (body - labelH) / 2 + 8
      caption.place(x: rtl ? width - labelW - 12 : 12, y: capY, width: labelW, height: labelH)
      let lead = rtl == stack ? width - groupW - 12 : 12
      let mid = stack ? labelH + 14 + groupH / 2 : body / 2 + 8
      companion?.place(
        x: rtl ? lead + groupW - compSize.width : lead, y: mid - compSize.height / 2,
        width: compSize.width, height: compSize.height)
      control.place(
        x: rtl ? lead : lead + groupW - ctlSize.width, y: mid - ctlSize.height / 2,
        width: ctlSize.width, height: ctlSize.height)
    }
    return ceil(body + 16)
  }
}

extension TerminalAppearance {
  private var usesP3: Bool { preset == .nord || preset == .ghostty }
  func color(for slot: TerminalColorSlot) -> NativeColor {
    guard let hex = UInt32(colorHex(slot).dropFirst(), radix: 16) else { return .clear }
    let comp: (Int) -> CGFloat = { CGFloat((hex >> $0) & 255) / 255 }
    return usesP3
      ? NativeColor(displayP3Red: comp(16), green: comp(8), blue: comp(0), alpha: 1)
      : .sRGB(red: comp(16), green: comp(8), blue: comp(0))
  }
  func hex(for color: NativeColor) -> String? {
    guard let space = CGColorSpace(name: usesP3 ? CGColorSpace.displayP3 : CGColorSpace.sRGB),
      let comps = color.cgColor.converted(to: space, intent: .defaultIntent, options: nil)?
        .components, comps.count >= 3
    else { return nil }
    return "#"
      + comps.prefix(3).map {
        let byte = Int((min(1, max(0, $0)) * 255).rounded())
        return (byte < 16 ? "0" : "") + String(byte, radix: 16)
      }.joined()
  }
}

extension ColorWell {
  fileprivate func configure(label: String, target: AnyObject, action: Selector) {
    configureAccessibility(label: label)
    #if os(macOS)
      colorWellStyle = .minimal
      self.target = target
      self.action = action
      isContinuous = false
    #else
      supportsAlpha = false
      title = label
      addTarget(target, action: action, for: .valueChanged)
    #endif
  }
  #if os(macOS)
    fileprivate static let rowHeight: CGFloat = 26
    fileprivate var pickedColor: NativeColor? {
      get { color }
      set { if let newValue, color != newValue { color = newValue } }
    }
    fileprivate func setHint(label: String, hex: String) { toolTip = "\(label)  \(hex)" }
  #else
    fileprivate static let rowHeight: CGFloat = 44
    fileprivate var pickedColor: NativeColor? {
      get { selectedColor }
      set { if selectedColor != newValue { selectedColor = newValue } }
    }
    fileprivate func setHint(label: String, hex: String) { accessibilityValue = hex }
  #endif
}

private final class TerminalPaletteView: NativeLayoutView {
  private static let roles = Array(TerminalColorSlot.allCases.prefix(6))
  private var wells: [TerminalColorSlot: ColorWell] = [:]
  private var labels: [TerminalColorSlot: NativeLabel] = [:]
  private let ansi = NativeLabel("ANSI colors", font: .preferredFont(forTextStyle: .subheadline))
  private let reset = NativeButton("Reset colors")
  private var preferences: TerminalAppearance?
  private var wasEnabled = false
  var onChange: ((TerminalColorSlot, String) -> Void)?
  var onReset: (() -> Void)?
  override init(frame: CGRect) {
    super.init(frame: frame)
    for slot in TerminalColorSlot.allCases {
      let well = ColorWell(frame: .zero)
      well.configure(label: slot.label, target: self, action: #selector(changeColor(_:)))
      wells[slot] = well
      addSubview(well)
      if Self.roles.contains(slot) {
        let caption = NativeLabel(slot.label, font: .preferredFont(forTextStyle: .caption1))
        caption.align(.center)
        labels[slot] = caption
        addSubview(caption)
      }
    }
    reset.onPress = { [weak self] in self?.onReset?() }
    for view in [ansi, reset] as [NativeView] { addSubview(view) }
  }
  func display(_ current: TerminalAppearance, enabled: Bool) {
    guard current != preferences || wasEnabled != enabled else { return }
    wasEnabled = enabled
    preferences = current
    for (slot, well) in wells {
      well.isEnabled = enabled
      well.pickedColor = current.color(for: slot)
      well.setHint(label: slot.label, hex: current.colorHex(slot))
    }
    reset.isEnabled = enabled
  }
  @objc private func changeColor(_ sender: ColorWell) {
    guard sender.isEnabled, let slot = wells.first(where: { $0.value === sender })?.key,
      let color = sender.pickedColor, let preferences
    else { return }
    self.preferences = nil
    if let value = preferences.hex(for: color) { onChange?(slot, value) }
    if self.preferences == nil { display(preferences, enabled: true) }
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? bounds.width
    return CGSize(width: width, height: layoutPalette(at: width, place: false))
  }
  override func arrange(in rect: CGRect) { _ = layoutPalette(at: rect.width, place: true) }
  private func layoutPalette(at width: CGFloat, place: Bool) -> CGFloat {
    let wellH = ColorWell.rowHeight
    let gap: CGFloat = 6
    let cols = width >= ((labels.values.map(\.lineWidth).max() ?? 75) + gap) * 6 ? 6 : 3
    let stride = (width + gap) / CGFloat(cols)
    let colW = max(1, stride - gap)
    let labelH = labels.values.map { $0.height(for: colW) }.max() ?? 0
    let rowH = labelH + 3 + wellH + gap
    if place {
      for (idx, slot) in Self.roles.enumerated() {
        let left = CGFloat(idx % cols) * stride
        let top = CGFloat(idx / cols) * rowH
        labels[slot]?.place(x: left, y: top, width: colW, height: labelH)
        wells[slot]?.place(x: left, y: top + labelH + 3, width: colW, height: wellH)
      }
    }
    var top = rowH * CGFloat(Self.roles.count / cols)
    let button = reset.contentSizeThatFits()
    let line = max(button.height, wellH)
    if place {
      ansi.place(x: 0, y: top, width: max(1, width - button.width - gap), height: line)
      reset.place(x: width - button.width, y: top, width: button.width, height: line)
    }
    top += line + gap
    let ansiCols = width + gap >= 8 * (wellH + gap) ? 8 : 4
    let ansiStride = (width + gap) / CGFloat(ansiCols)
    if place {
      for idx in 0..<16 {
        let left = CGFloat(idx % ansiCols) * ansiStride
        let rowY = top + CGFloat(idx / ansiCols) * (wellH + gap)
        wells[.ansi(idx)]?.place(x: left, y: rowY, width: max(1, ansiStride - gap), height: wellH)
      }
    }
    return top + CGFloat(16 / ansiCols) * (wellH + gap)
  }
}

final class TerminalConfigEditor: NativeLayoutView {
  #if os(macOS)
    private let container = NSTextView.scrollableTextView()
    private var editor: NSTextView? { container.documentView as? NSTextView }
    private var editorText: String {
      get { editor?.string ?? "" }
      set { editor?.string = newValue }
    }
    private func setEditable(_ flag: Bool) { editor?.isEditable = flag }
    private func styleEditor() {
      container.setSurface(border: .separator, borderWidth: 1, cornerRadius: 8)
    }
    private func setupEditor() -> Notification.Name {
      container.borderType = .noBorder
      container.layer?.masksToBounds = true
      if let editor {
        editor.textColor = .textColor
        editor.textContainerInset = NSSize(width: 7, height: 9)
        editor.font = .monospaced(size: 12)
        editor.identify("settings.terminal-config", label: "Ghostty configuration")
        for path in [
          \.isRichText, \.importsGraphics, \.isAutomaticQuoteSubstitutionEnabled,
          \.isAutomaticDashSubstitutionEnabled, \.isAutomaticTextReplacementEnabled,
          \.isAutomaticSpellingCorrectionEnabled, \.isContinuousSpellCheckingEnabled,
        ] as [ReferenceWritableKeyPath<NSTextView, Bool>] { editor[keyPath: path] = false }
      }
      return NSText.didChangeNotification
    }
  #else
    private let editor = UITextView()
    private var container: NativeView { editor }
    private var editorText: String {
      get { editor.text ?? "" }
      set { editor.text = newValue }
    }
    private func setEditable(_ flag: Bool) { editor.isEditable = flag }
    private func styleEditor() {
      editor.setSurface(
        background: .groupedSurfaceFill, border: .separator, borderWidth: 1, cornerRadius: 8)
    }
    private func setupEditor() -> Notification.Name {
      editor.font = .monospaced(size: 14)
      editor.autocapitalizationType = .none
      editor.autocorrectionType = .no
      editor.smartQuotesType = .no
      editor.smartDashesType = .no
      editor.spellCheckingType = .no
      editor.identify("settings.terminal-config", label: "Ghostty configuration")
      return UITextView.textDidChangeNotification
    }
  #endif
  private let apply = NativeButton("Apply")
  private let revert = NativeButton("Revert")
  private var saved = ""
  private var enabled = true
  var onApply: ((String) -> Void)?
  var onDraftChanged: (() -> Void)?
  var isDirty: Bool { draft != saved }
  var draft: String {
    get { editorText }
    set {
      guard draft != newValue else { return }
      editorText = newValue
      changed()
    }
  }
  override init(frame: CGRect) {
    super.init(frame: frame)
    let name = setupEditor()
    styleEditor()
    onAppearanceChange { [weak self] in self?.styleEditor() }
    apply.onPress = { [weak self] in
      if let self, self.enabled, self.isDirty { self.onApply?(self.draft) }
    }
    revert.onPress = { [weak self] in if let self { self.draft = self.saved } }
    for view in [container, apply, revert] as [NativeView] { addSubview(view) }
    NotificationCenter.default.addObserver(
      self, selector: #selector(changed), name: name, object: editor)
  }
  func display(_ text: String, enabled: Bool) {
    let preserveDraft = isDirty
    saved = text
    self.enabled = enabled
    if !preserveDraft { draft = text }
    setEditable(enabled)
    updateButtons()
  }
  @objc private func changed() {
    updateButtons()
    onDraftChanged?()
  }
  private func updateButtons() {
    let active = enabled && isDirty
    apply.isEnabled = active
    revert.isEnabled = active
  }
  private var buttonHeight: CGFloat { max(44, apply.contentSizeThatFits().height) }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    CGSize(width: limit.width ?? bounds.width, height: 156 + buttonHeight)
  }
  override func arrange(in rect: CGRect) {
    container.place(x: 0, y: 0, width: rect.width, height: 150)
    let height = buttonHeight
    let width = min(rect.width / 2 - 6, max(80, apply.contentSizeThatFits().width))
    apply.place(x: rect.width - width, y: 156, width: width, height: height)
    revert.place(x: apply.frame.minX - width - 8, y: 156, width: width, height: height)
  }
}
