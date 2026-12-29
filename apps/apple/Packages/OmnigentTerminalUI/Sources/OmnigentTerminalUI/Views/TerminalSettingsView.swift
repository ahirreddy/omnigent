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
  private let form = FormContent(frame: .zero), palette = TerminalPaletteView(frame: .zero), overrides = TerminalConfigEditor(frame: .zero), message = NativeLabel()
  private let (preset, pointsMenu, font, history, clipboard) = (NativeChoicePicker(), NativeChoicePicker(), NativeChoicePicker(), NativeChoicePicker(), NativeChoicePicker())
  private let (blink, smoothScroll) = (NativeToggle(), NativeToggle()), size = NativeStepper(range: TerminalPreferences.fontSizes, step: 1), runtimeSource: GhosttyRuntimeSource
  private lazy var scroll = NativeScrollPane(content: form)
  private var preferences: TerminalAppearance, families: [String] = [], context = NativeViewContext(), settings: [TerminalSetting] = []
  private var (startupWarning, errorMessage): (String?, String?) = (nil, nil), fontTask: Task<Void, Never>?, defaultsObservation: NativeDefaultsObservation?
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
      if let skipped = runtime.skippedConfiguration { (preferences.customConfig, startupWarning) = (skipped.text, skipped.warning) }
    } catch { (preferences, errorMessage) = (TerminalPreferences.load(over: .system()), error.description) }
    super.init(frame: .zero)
    form.measure = { [weak self] width, place in self?.arrangeForm(width, place: place) ?? 0 }
    addSubview(scroll)
    attachmentDidChange = { [weak self] in if $0 { self?.loadFamilies() } }
    onAppearanceChange { [weak self] in self?.refresh() }
    installControls()
    refresh()
    defaultsObservation = NativeDefaultsObservation(.standard) { [weak self] in self?.refreshExternalDefaults() }
  }
  /// Applies settings search requests and any disabled state inherited from the host.
  public func update(in context: NativeViewContext) {
    self.context = context
    settings.forEach { $0.update(context) }
    font.isEnabled = context.isEnabled && !families.isEmpty
    overrides.display(preferences.customConfig, enabled: context.isEnabled)
    updatePalette()
  }
  /// The full form's height at the width available in a settings pane.
  public func sizeThatFits(width: CGFloat) -> CGSize { CGSize(width: width, height: arrangeForm(width, place: false)) }
  /// Preferred size for the settings form.
  public override func preferredSize(in limit: ControlSizeLimit) -> CGSize { sizeThatFits(width: limit.width ?? (bounds.width > 0 ? bounds.width : 480)) }
  /// Lays out the scrollable settings form.
  public override func arrange(in rect: CGRect) { scroll.place(in: rect) }
  private func installControls() {
    section("Appearance", rows: [makeRow("Preset", "preset", preset)])
    section("Font", rows: [makeRow("Size", "font-size", size, companion: pointsMenu), makeRow("Family", "font-family", font)])
    var behavior: [NativeView] = [makeRow("Scrollback", "scrollback", history)]
    #if os(macOS)
      behavior.append(makeRow("Use Option as Alt", "option-as-alt", optionAsAlt))
    #endif
    behavior += [makeRow("Blinking cursor", "cursor-blink", blink), makeRow("Smooth scrolling", "smooth-scrolling", smoothScroll)]
    section("Behavior", rows: behavior)
    section(
      "Clipboard", rows: [makeRow("Copying from terminals", "clipboard", clipboard)],
      footer: "Allowing copying also lets terminal programs silently replace your clipboard with text or commands you didn\u{2019}t intend to paste.")
    section("Colors", rows: [palette])
    message.textColor = .systemOrange
    section(
      "Ghostty configuration", rows: [overrides, message],
      footer: "Local overrides take precedence over the controls above. Enter one setting per line, such as font-size = 15. Apply or revert your draft to edit colors.")
    configureActions()
  }
  private func section(_ title: String, rows: [NativeView], footer: String? = nil) {
    let label = NativeLabel(title, font: .preferredFont(forTextStyle: .headline))
    label.isHeading = true
    form.addSubview(label)
    form.addSubview(TerminalSettingsCard(rows: rows))
    if let footer { form.addSubview(NativeLabel(footer, font: .preferredFont(forTextStyle: .caption1), secondary: true)) }
  }
  private func makeRow(_ label: String, _ suffix: String, _ control: NativeControl, companion: NativeChoicePicker? = nil) -> TerminalSetting {
    let row = TerminalSetting(label, id: "settings.terminal-\(suffix)", control: control, companion: companion) { [weak self] in self?.scroll.reveal($0) }
    settings.append(row)
    return row
  }
  private func edit(_ change: (inout TerminalAppearance) -> Void) {
    var candidate = preferences
    change(&candidate)
    guard candidate != preferences else { return }
    do {
      let runtime = try runtimeSource()
      try runtime.update(appearance: TerminalPreferences.merge(candidate, into: runtime.appearance))
      TerminalPreferences.save(candidate)
      (preferences, startupWarning, errorMessage) = (runtime.appearance, nil, nil)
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
  private func setCase<Choice: CaseIterable & Equatable>(_ picker: NativeChoicePicker, _ current: Choice, title: (Choice) -> String) {
    let all = Array(Choice.allCases)
    setChoices(picker, all.map(title), selection: all.firstIndex(of: current) ?? 0)
  }
  private func refreshExternalDefaults() {
    refreshClipboard()
    updatePalette()
    let storedSmooth = TerminalPreferences.smoothScrollingEnabled()
    if preferences.smoothScrolling != storedSmooth { (preferences.smoothScrolling, smoothScroll.isOn) = (storedSmooth, storedSmooth) }
  }
  private func refreshClipboard() { setCase(clipboard, TerminalClipboardPolicy.current(), title: \.title) }
  private func refresh() {
    setCase(preset, preferences.preset, title: \.label)
    let sizes = Set([8.0, 9, 10, 11, 12, 13, 14, 15, 16, 18, 20, 22, 24, 28, 32, 36, 40, 48, preferences.fontSize]).sorted()
    setChoices(pointsMenu, sizes.map { "\($0.formatted()) pt" }, selection: sizes.firstIndex(of: preferences.fontSize) ?? 0)
    pointsMenu.onSelect = { [weak self] id in if let idx = Int(id), sizes.indices.contains(idx) { self?.edit { $0.fontSize = sizes[idx] } } }
    (size.value, blink.isOn, smoothScroll.isOn) = (preferences.fontSize, preferences.cursorBlink, preferences.smoothScrolling)
    size.configureAccessibility(value: "\(preferences.fontSize.formatted()) pt")
    #if os(macOS)
      optionAsAlt.isOn = preferences.optionAsAlt
    #endif
    let fallback = TerminalFonts.systemFamily ?? "Default"
    let titles = families.isEmpty ? [preferences.fontFamily ?? fallback] : ["System (\(fallback))"] + families
    setChoices(font, titles, selection: families.isEmpty ? 0 : (preferences.fontFamily.flatMap(families.firstIndex(of:)).map { $0 + 1 } ?? 0))
    setCase(history, preferences.scrollback, title: \.label)
    refreshClipboard()
    let issue = errorMessage ?? startupWarning
    (message.isHidden, message.value) = (issue == nil, issue ?? "")
    update(in: context)
    settings.forEach { $0.invalidateMeasurement() }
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
  private func bindCase<Choice: CaseIterable & Sendable>(_ picker: NativeChoicePicker, _ action: @escaping @MainActor (Choice) -> Void) {
    let all = Array(Choice.allCases)
    picker.onSelect = { id in if let idx = Int(id), all.indices.contains(idx) { action(all[idx]) } }
  }
  private func bindEdit<Value>(_ change: @escaping @MainActor (inout TerminalAppearance, Value) -> Void) -> @MainActor (Value) -> Void {
    { [weak self] value in self?.edit { change(&$0, value) } }
  }
  private func configureActions() {
    bindCase(preset, bindEdit { $0.applyPreset($1) })
    palette.onChange = { [weak self] slot, hex in self?.edit { $0.setColorHex(hex, for: slot) } }
    palette.onReset = { [weak self] in self?.edit { app in TerminalColorSlot.allCases.forEach { app.setColorHex(nil, for: $0) } } }
    overrides.onDraftChanged = { [weak self] in
      guard let self else { return }
      updatePalette()
      if !overrides.isDirty, errorMessage != nil {
        errorMessage = nil
        refresh()
      }
    }
    (overrides.onApply, size.onChange, blink.onChange, smoothScroll.onChange) = (
      bindEdit { $0.customConfig = $1 }, bindEdit { $0.fontSize = $1 }, bindEdit { $0.cursorBlink = $1 }, bindEdit { $0.smoothScrolling = $1 })
    #if os(macOS)
      optionAsAlt.onChange = bindEdit { $0.optionAsAlt = $1 }
    #endif
    font.onSelect = { [weak self] id in
      guard let self, !self.families.isEmpty, let idx = Int(id) else { return }
      if idx == 0 {
        self.edit { $0.fontFamily = nil }
      } else if self.families.indices.contains(idx - 1) {
        self.edit { $0.fontFamily = self.families[idx - 1] }
      }
    }
    bindCase(history, bindEdit { $0.scrollback = $1 })
    bindCase(clipboard) { [weak self] (policy: TerminalClipboardPolicy) in
      UserDefaults.standard.set(policy.rawValue, forKey: TerminalClipboardPolicy.key)
      self?.refresh()
    }
  }
  private func arrangeForm(_ width: CGFloat, place: Bool) -> CGFloat {
    let inset: CGFloat = 20, column = max(1, width - 2 * inset)
    var top: CGFloat = 20
    for child in form.subviews where !child.isHidden {
      let label = child as? NativeLabel
      let isHeading = label?.isHeading == true
      if isHeading, top > 20 { top += 22 }
      let margin: CGFloat = label != nil ? 10 : 0
      let avail = max(1, column - 2 * margin)
      let height = label?.height(for: avail) ?? child.contentSizeThatFits(width: avail).height
      if place { child.place(x: inset + margin, y: top, width: avail, height: height) }
      top += height + (isHeading ? 10 : 8)
    }
    return top + 16
  }
}

private final class TerminalSettingsCard: NativeLayoutView {
  private let rows: [NativeView]
  private var separators: [CGRect] = []
  init(rows: [NativeView]) {
    self.rows = rows
    super.init(frame: .zero)
    rows.forEach { addSubview($0) }
    #if os(macOS)
      onAppearanceChange { [weak self] in self?.needsDisplay = true }
    #else
      setSurface(background: .groupedSurfaceFill, cornerRadius: 12)
      onAppearanceChange { [weak self] in self?.setSurface(background: .groupedSurfaceFill, cornerRadius: 12) }
    #endif
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? bounds.width
    return CGSize(width: width, height: layoutRows(at: width, place: false))
  }
  override func arrange(in rect: CGRect) {
    _ = layoutRows(at: rect.width, place: true)
    #if os(macOS)
      needsDisplay = true
    #else
      setNeedsDisplay()
    #endif
  }
  private func layoutRows(at width: CGFloat, place: Bool) -> CGFloat {
    let pad: CGFloat = 10, gap: CGFloat = 20, avail = max(1, width - 2 * pad)
    let visible = rows.filter { !$0.isHidden }
    var top = pad
    var lines: [CGRect] = []
    for (idx, row) in visible.enumerated() {
      if idx > 0 {
        lines.append(CGRect(x: pad, y: top + gap / 2, width: avail, height: 1))
        top += gap
      }
      let height = (row as? NativeLabel)?.height(for: avail) ?? ceil(max(0, row.contentSizeThatFits(width: avail).height))
      if place { row.place(x: pad, y: top, width: avail, height: height) }
      top += height
    }
    if place { separators = lines }
    return visible.isEmpty ? 0 : top + pad
  }
  override func draw(_ rect: CGRect) {
    #if os(macOS)
      NSColor.labelColor.withAlphaComponent(0.035).setFill()
      NSBezierPath(roundedRect: bounds, xRadius: 12, yRadius: 12).fill()
      NSColor.separatorColor.withAlphaComponent(0.12).setFill()
      for sep in separators where sep.intersects(rect) { sep.fill() }
    #else
      guard let ctx = UIGraphicsGetCurrentContext() else { return }
      ctx.setFillColor(UIColor.separator.resolvedColor(with: traitCollection).cgColor)
      for sep in separators where sep.intersects(rect) { ctx.fill(sep) }
    #endif
  }
}

private final class TerminalSetting: NativeLayoutView {
  let caption: NativeLabel, control: NativeControl
  private let companion: NativeChoicePicker?
  private var reveal: NativeSettingsRowReveal?
  private var lastContext = NativeViewContext()
  init(_ title: String, id: String, control: NativeControl, companion: NativeChoicePicker? = nil, revealRow: @escaping (NativeView) -> Void) {
    (self.control, self.companion, caption) = (control, companion, NativeLabel(title, font: .preferredFont(forTextStyle: .body)))
    super.init(frame: .zero)
    [caption, companion, control].compactMap(\.self).forEach { addSubview($0) }
    caption.configureAccessibility(isElement: false)
    control.identify(id, label: title)
    companion?.identify(id + "-choices", label: title)
    reveal = NativeSettingsRowReveal(id, row: self, control: control, reveal: revealRow)
    attachmentDidChange = { [weak self] attached in
      guard attached, let self else { return }
      self.refreshSurface()
      self.reveal?.revealIfMounted()
    }
    onAppearanceChange { [weak self] in self?.refreshSurface() }
  }
  func update(_ context: NativeViewContext) {
    lastContext = context
    control.isEnabled = context.isEnabled
    companion?.isEnabled = context.isEnabled
    refreshSurface()
  }
  private func refreshSurface() {
    setSurface(background: reveal?.update(in: lastContext), cornerRadius: 6)
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? bounds.width
    return CGSize(width: width, height: layoutRow(at: width, place: false))
  }
  override func arrange(in rect: CGRect) { _ = layoutRow(at: rect.width, place: true) }
  private func layoutRow(at width: CGFloat, place: Bool) -> CGFloat {
    let available = max(1, width)
    var (ctlSize, compSize) = (control.intrinsicContentSize, companion?.intrinsicContentSize ?? .zero)
    #if os(macOS)
      if let picker = control as? NativeChoicePicker { ctlSize.width = max(ctlSize.width, ceil(picker.attributedTitle.size().width) + 40) }
    #else
      if let button = control as? UIButton {
        let fit = button.sizeThatFits(CGSize(width: available, height: .greatestFiniteMagnitude))
        var width = max(ctlSize.width, ceil(fit.width))
        if let picker = control as? NativeChoicePicker, let title = picker.selectedTitle {
          let font = button.titleLabel?.font ?? UIFont.preferredFont(forTextStyle: .body)
          let titleWidth = ceil((title as NSString).size(withAttributes: [.font: font]).width) + 48
          width = max(width, min(available, titleWidth))
        }
        ctlSize = CGSize(width: width, height: max(44, ceil(fit.height)))
      }
      if let companionButton = companion {
        let fit = companionButton.sizeThatFits(CGSize(width: available, height: .greatestFiniteMagnitude))
        var width = max(compSize.width, ceil(fit.width))
        if let title = companionButton.selectedTitle {
          let font = companionButton.titleLabel?.font ?? UIFont.preferredFont(forTextStyle: .body)
          let titleWidth = ceil((title as NSString).size(withAttributes: [.font: font]).width) + 48
          width = max(width, min(available, titleWidth))
        }
        compSize = CGSize(width: width, height: max(44, ceil(fit.height)))
      }
    #endif
    ctlSize.width = min(available, max(1, ctlSize.width))
    compSize.width = min(compSize.width, max(0, available - ctlSize.width - 8))
    let (groupW, groupH) = (ctlSize.width + (companion == nil ? 0 : compSize.width + 8), max(ctlSize.height, compSize.height))
    let stack = caption.lineWidth + groupW + 12 > available
    let labelW = stack ? available : max(1, available - groupW - 12), labelH = caption.height(for: labelW)
    let body = stack ? labelH + 6 + groupH : max(labelH, groupH)
    if place {
      let rtl = isLayoutRightToLeft
      let (lead, mid) = (rtl == stack ? width - groupW : 0, stack ? labelH + 6 + groupH / 2 : body / 2)
      caption.place(x: rtl ? width - labelW : 0, y: stack ? 0 : (body - labelH) / 2, width: labelW, height: labelH)
      companion?.place(x: rtl ? lead + groupW - compSize.width : lead, y: mid - compSize.height / 2, width: compSize.width, height: compSize.height)
      control.place(x: rtl ? lead : lead + groupW - ctlSize.width, y: mid - ctlSize.height / 2, width: ctlSize.width, height: ctlSize.height)
    }
    return ceil(body)
  }
}

extension TerminalAppearance {
  private var usesP3: Bool { preset == .nord || preset == .ghostty }
  func color(for slot: TerminalColorSlot) -> NativeColor {
    guard let hex = UInt32(colorHex(slot).dropFirst(), radix: 16) else { return .clear }
    let comp: (Int) -> CGFloat = { CGFloat((hex >> $0) & 255) / 255 }
    return usesP3 ? NativeColor(displayP3Red: comp(16), green: comp(8), blue: comp(0), alpha: 1) : .sRGB(red: comp(16), green: comp(8), blue: comp(0))
  }
  func hex(for color: NativeColor) -> String? {
    guard let space = CGColorSpace(name: usesP3 ? CGColorSpace.displayP3 : CGColorSpace.sRGB),
      let comps = color.cgColor.converted(to: space, intent: .defaultIntent, options: nil)?.components, comps.count >= 3 else { return nil }
    return "#" + comps.prefix(3).map {
      let byte = Int((min(1, max(0, $0)) * 255).rounded())
      return (byte < 16 ? "0" : "") + String(byte, radix: 16)
    }.joined()
  }
}

extension ColorWell {
  fileprivate func configure(label: String, target: AnyObject, action: Selector) {
    configureAccessibility(label: label)
    #if os(macOS)
      (colorWellStyle, self.target, self.action, isContinuous) = (.minimal, target, action, false)
    #else
      (supportsAlpha, title) = (false, label)
      addTarget(target, action: action, for: .valueChanged)
    #endif
  }
  #if os(macOS)
    fileprivate static let rowHeight: CGFloat = 26
    fileprivate var pickedColor: NativeColor? { get { color } set { if let newValue, color != newValue { color = newValue } } }
    fileprivate func setHint(label: String, hex: String) { toolTip = "\(label)  \(hex)" }
  #else
    fileprivate static let rowHeight: CGFloat = 44
    fileprivate var pickedColor: NativeColor? { get { selectedColor } set { if selectedColor != newValue { selectedColor = newValue } } }
    fileprivate func setHint(label: String, hex: String) { accessibilityValue = hex }
  #endif
}

private final class TerminalPaletteView: NativeLayoutView {
  private static let roles = Array(TerminalColorSlot.allCases.prefix(6))
  private var wells: [TerminalColorSlot: ColorWell] = [:], labels: [TerminalColorSlot: NativeLabel] = [:], preferences: TerminalAppearance?, wasEnabled = false
  private let ansi = NativeLabel("ANSI colors", font: .preferredFont(forTextStyle: .subheadline)), reset = NativeButton("Reset colors")
  var onChange: ((TerminalColorSlot, String) -> Void)?, onReset: (() -> Void)?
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
    [ansi, reset].forEach { addSubview($0) }
  }
  func display(_ current: TerminalAppearance, enabled: Bool) {
    guard current != preferences || wasEnabled != enabled else { return }
    (wasEnabled, preferences, reset.isEnabled) = (enabled, current, enabled)
    for (slot, well) in wells {
      (well.isEnabled, well.pickedColor) = (enabled, current.color(for: slot))
      well.setHint(label: slot.label, hex: current.colorHex(slot))
    }
  }
  @objc private func changeColor(_ sender: ColorWell) {
    guard sender.isEnabled, let slot = wells.first(where: { $0.value === sender })?.key, let color = sender.pickedColor, let preferences else { return }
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
    let (wellH, gap) = (ColorWell.rowHeight, CGFloat(6))
    let cols = width >= ((labels.values.map(\.lineWidth).max() ?? 75) + gap) * 6 ? 6 : 3
    let stride = (width + gap) / CGFloat(cols), colW = max(1, stride - gap)
    let labelH = labels.values.map { $0.height(for: colW) }.max() ?? 0, rowH = labelH + 3 + wellH + gap
    if place {
      for (idx, slot) in Self.roles.enumerated() {
        let (left, top) = (CGFloat(idx % cols) * stride, CGFloat(idx / cols) * rowH)
        labels[slot]?.place(x: left, y: top, width: colW, height: labelH)
        wells[slot]?.place(x: left, y: top + labelH + 3, width: colW, height: wellH)
      }
    }
    var top = rowH * CGFloat(Self.roles.count / cols)
    let button = reset.contentSizeThatFits(), line = max(button.height, wellH)
    if place {
      ansi.place(x: 0, y: top, width: max(1, width - button.width - gap), height: line)
      reset.place(x: width - button.width, y: top, width: button.width, height: line)
    }
    top += line + gap
    let ansiCols = width + gap >= 8 * (wellH + gap) ? 8 : 4, ansiStride = (width + gap) / CGFloat(ansiCols)
    if place {
      for idx in 0..<16 {
        wells[.ansi(idx)]?.place(x: CGFloat(idx % ansiCols) * ansiStride, y: top + CGFloat(idx / ansiCols) * (wellH + gap), width: max(1, ansiStride - gap), height: wellH)
      }
    }
    return top + CGFloat(16 / ansiCols) * (wellH + gap)
  }
}

final class TerminalConfigEditor: NativeLayoutView {
  #if os(macOS)
    private let container = NSTextView.scrollableTextView()
    private var editor: NSTextView? { container.documentView as? NSTextView }
    private var editorText: String { get { editor?.string ?? "" } set { editor?.string = newValue } }
    private func setEditable(_ flag: Bool) { editor?.isEditable = flag }
    private func styleEditor() {
      container.setSurface(
        background: NSColor.labelColor.withAlphaComponent(0.03),
        border: NSColor.separatorColor.withAlphaComponent(0.2), borderWidth: 1, cornerRadius: 8)
    }
    private func setupEditor() -> Notification.Name {
      container.borderType = .noBorder
      container.drawsBackground = false
      container.layer?.masksToBounds = true
      if let editor {
        editor.drawsBackground = false
        (editor.textColor, editor.textContainerInset, editor.font) = (.textColor, NSSize(width: 7, height: 9), .monospaced(size: 12))
        editor.identify("settings.terminal-config", label: "Ghostty configuration")
        ([\.isRichText, \.importsGraphics, \.isAutomaticQuoteSubstitutionEnabled, \.isAutomaticDashSubstitutionEnabled, \.isAutomaticTextReplacementEnabled, \.isAutomaticSpellingCorrectionEnabled, \.isContinuousSpellCheckingEnabled] as [ReferenceWritableKeyPath<NSTextView, Bool>]).forEach { editor[keyPath: $0] = false }
      }
      return NSText.didChangeNotification
    }
  #else
    private let editor = UITextView()
    private var container: NativeView { editor }
    private var editorText: String { get { editor.text ?? "" } set { editor.text = newValue } }
    private func setEditable(_ flag: Bool) { editor.isEditable = flag }
    private func styleEditor() { editor.setSurface(background: .groupedSurfaceFill, border: .separator, borderWidth: 1, cornerRadius: 8) }
    private func setupEditor() -> Notification.Name {
      (editor.font, editor.autocapitalizationType, editor.autocorrectionType, editor.smartQuotesType, editor.smartDashesType, editor.spellCheckingType) = (.monospaced(size: 14), .none, .no, .no, .no, .no)
      editor.identify("settings.terminal-config", label: "Ghostty configuration")
      return UITextView.textDidChangeNotification
    }
  #endif
  private let (apply, revert) = (NativeButton("Apply"), NativeButton("Revert"))
  private var (saved, enabled) = ("", true)
  var onApply: ((String) -> Void)?, onDraftChanged: (() -> Void)?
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
    apply.onPress = { [weak self] in if let self, self.enabled, self.isDirty { self.onApply?(self.draft) } }
    revert.onPress = { [weak self] in if let self { self.draft = self.saved } }
    [container, apply, revert].forEach { addSubview($0) }
    NotificationCenter.default.addObserver(self, selector: #selector(changed), name: name, object: editor)
  }
  func display(_ text: String, enabled: Bool) {
    let preserveDraft = isDirty
    (saved, self.enabled) = (text, enabled)
    if !preserveDraft { draft = text }
    setEditable(enabled)
    updateButtons()
  }
  @objc private func changed() {
    updateButtons()
    onDraftChanged?()
  }
  private func updateButtons() { (apply.isEnabled, revert.isEnabled) = (enabled && isDirty, enabled && isDirty) }
  private var buttonHeight: CGFloat { max(44, apply.contentSizeThatFits().height) }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize { CGSize(width: limit.width ?? bounds.width, height: 156 + buttonHeight) }
  override func arrange(in rect: CGRect) {
    container.place(x: 0, y: 0, width: rect.width, height: 150)
    let (height, width) = (buttonHeight, min(rect.width / 2 - 6, max(80, apply.contentSizeThatFits().width)))
    apply.place(x: rect.width - width, y: 156, width: width, height: height)
    revert.place(x: apply.frame.minX - width - 8, y: 156, width: width, height: height)
  }
}
