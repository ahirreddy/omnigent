public import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

nonisolated extension String {
  var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
  var trimmedSpaces: String { trimmingCharacters(in: .whitespaces) }
}
extension Set {
  mutating func toggle(_ member: Element) {
    if contains(member) { remove(member) } else { insert(member) }
  }
}
extension NativeValue {
  init(_ get: @escaping @MainActor () -> Value, _ set: @escaping @MainActor (Value) -> Void) {
    self.init(get: get, set: set)
  }
  static func readOnly(_ get: @escaping @MainActor () -> Value) -> Self { Self(get, { _ in }) }
}
extension ObservedContent {
  convenience init<Value: Equatable>(
    _ read: @escaping @MainActor () -> Value, _ render: @escaping @MainActor (Value) -> NativeView?
  ) { self.init(reading: read, render: render) }
}
extension SettingsContent {
  func hostForm(_ build: (NativeValue<Self>) -> NativeView) -> NativeView {
    ContentFormHost(self, build: build)
  }
  func refreshForm(_ view: NativeView) { (view as? ContentFormHost<Self>)?.input.value = self }
}

func vStack(_ spacing: CGFloat = 8, insets: ContentInsets = .zero, _ views: [NativeView])
  -> NativeStack
{ NativeStack(spacing: spacing, insets: insets, views: views) }
func hStack(_ spacing: CGFloat = 8, _ views: [NativeView]) -> NativeStack {
  NativeStack(.horizontal, spacing: spacing, views: views)
}
func settingsRow(
  leading: NativeView? = nil, _ middle: NativeView, trailing: [NativeView] = [],
  spacing: CGFloat = 8, alignment: NativeStack.Alignment = .center
) -> NativeStack {
  let row = NativeStack(.horizontal, spacing: spacing, alignment: alignment)
  if let leading { row.append(leading) }
  row.append(middle, share: 1)
  for item in trailing { row.append(item) }
  return row
}
func settingsForm(
  in ctx: NativeViewContext, spacing: CGFloat = Theme.Spacing.extraLarge,
  _ build: @MainActor (SettingsColumn) -> [NativeView]
) -> SettingsColumn {
  let form = SettingsColumn(in: ctx)
  form.stack.spacing = spacing
  for view in build(form) { form.stack.append(view) }
  form.apply(ctx)
  return form
}

#if os(macOS)
  extension ContentAction {
    func applyPrimarySubmit(in ctx: NativeViewContext) {
      (isBordered, bezelStyle, keyEquivalent) = (true, .rounded, "\r")
    }
    func applyCancelKey() { keyEquivalent = "\u{1B}" }
    func applyCodeStyle(_ font: NativeFont) {
      (isBordered, bezelStyle, self.font) = (true, .rounded, font)
    }
  }
  extension NativeView {
    func matchesAnchor(_ anchor: String) -> Bool { accessibilityIdentifier() == anchor }
  }
#else
  extension ContentAction {
    func applyPrimarySubmit(in ctx: NativeViewContext) {
      configuration?.baseForegroundColor = .white
      configuration?.background.backgroundColor = ctx.controlAccent
    }
    func applyCancelKey() {}
    func applyCodeStyle(_ codeFont: NativeFont) {
      configuration?.titleTextAttributesTransformer = .init {
        var copy = $0
        copy.font = codeFont
        return copy
      }
    }
  }
  extension NativeView {
    func matchesAnchor(_ anchor: String) -> Bool { accessibilityIdentifier == anchor }
  }
#endif

final class SettingsColumn: NativeSlot {
  let stack = NativeStack(spacing: Theme.Spacing.extraLarge)
  private let observation = NativeObservation()
  private let defaults = SettingsDefaultsMonitor()
  private var ctx: NativeViewContext
  private var updates: [(NativeViewContext) -> Void] = []
  init(in ctx: NativeViewContext) {
    self.ctx = ctx
    super.init(frame: .zero)
    content = stack
  }
  func onUpdate(_ update: @escaping (NativeViewContext) -> Void) { updates.append(update) }
  func apply(_ ctx: NativeViewContext) {
    self.ctx = ctx
    defaults.watch(ctx.settingsDefaults) { [weak self] in self?.refresh() }
    refresh()
  }
  private func refresh() {
    observation.observe { [weak self] in
      guard let self else { return }
      for update in updates { update(ctx) }
      stack.invalidateMeasurement()
    }
  }
  func toggle(
    _ label: LocalizedStringResource, detail: LocalizedStringResource = "", identifier: String,
    isOn: NativeValue<Bool>
  ) -> NativeView {
    let row = SettingsSwitchRow(title: label, detail: detail, identifier: identifier, isOn: isOn)
    let view = row.makeView(in: ctx)
    onUpdate { view.apply(row, in: $0) }
    return view
  }
  func choice<Value: Equatable>(
    _ label: String, detail: String? = nil, identifier: String, selection: NativeValue<Value>,
    segmented: Bool = false, showsLabel: Bool = true, choices: [Value], title: (Value) -> String
  ) -> NativeView {
    let titles = choices.map(title)
    func index() -> Int? { choices.firstIndex(of: selection.value) }
    let control: NativeView
    if segmented {
      let seg = NativeSegments(label: label, id: identifier)
      seg.show(titles, selected: index() ?? -1)
      seg.onSelect = { if choices.indices.contains($0) { selection.value = choices[$0] } }
      onUpdate {
        seg.isEnabled = $0.isEnabled
        if let idx = index() { seg.show(titles, selected: idx) }
      }
      control = seg
    } else {
      let items = titles.enumerated().map { NativeMenuItem(title: $1, identifier: String($0)) }
      let picker = NativeChoicePicker(
        items: items, selectedID: index().map(String.init), label: label, id: identifier
      ) { if let idx = Int($0), choices.indices.contains(idx) { selection.value = choices[idx] } }
      onUpdate {
        picker.isEnabled = $0.isEnabled
        if let idx = index() { picker.selectedID = String(idx) }
      }
      control = picker
    }
    control.explain(detail)
    return showsLabel ? ContentPair(ctx.caption(label, detail: detail), control) : control
  }
  func pick(
    _ label: String, detail: String? = nil, id: String, selection: NativeValue<String>,
    options: [SettingChoice]
  ) -> NativeView {
    choice(label, detail: detail, identifier: id, selection: selection, choices: options.map(\.id))
    { chosen in options.first { $0.id == chosen }?.title ?? chosen }
  }
  func pickOptional(
    _ label: String, id: String, selection: NativeValue<String?>, options: [SettingChoice],
    noneTitle: String? = nil
  ) -> NativeView {
    let ids = (noneTitle == nil ? [] : [String?.none]) + options.map { Optional($0.id) }
    return choice(label, identifier: id, selection: selection, choices: ids) { chosen in
      options.first { $0.id == chosen }?.title ?? (noneTitle ?? "")
    }
  }
  func pointSize(
    _ label: String, identifier: String, value: NativeValue<Double>, range: ClosedRange<Double>,
    showsLabel: Bool = true
  ) -> NativeView {
    let readout = NativeLabel(
      "\(Int(value.value)) pt", font: .monospacedDigit(size: ctx.font(.body).pointSize), lines: 1)
    let stepper = NativeStepper(
      value: value.value, range: range, step: 1, label: label, id: identifier
    ) { [weak readout] in
      value.value = $0
      readout?.value = "\(Int($0)) pt"
    }
    onUpdate { [weak readout] in
      (stepper.isEnabled, stepper.value) = ($0.isEnabled, value.value)
      readout?.value = "\(Int(value.value)) pt"
    }
    let size = hStack(6, [readout, stepper])
    return showsLabel ? ContentPair(ctx.caption(label), size) : size
  }
}

func settingsGroup(
  _ title: String? = nil, footer: String? = nil, in ctx: NativeViewContext, rows: [NativeView]
) -> NativeStack {
  let controls = NativeStack(spacing: 10, insets: ContentInsets(10))
  controls.backdrop = ThemeBackdrop(.card(), in: ctx, radius: Theme.Radius.medium)
  for (idx, row) in rows.enumerated() {
    if idx != 0 { controls.append(contentDivider(), fixed: 1) }
    controls.append(row)
  }
  var views: [NativeView] = title.flatMap(\.nilIfEmpty).map { [ctx.formHeading($0)] } ?? []
  views.append(controls)
  if let footer = footer?.nilIfEmpty { views.append(ctx.formDetail(footer)) }
  return vStack(Theme.Spacing.small, views)
}

/// Reacts to settings written in other windows without replacing focused controls.
public final class SettingsDefaultsMonitor: NSObject {
  private var store: UserDefaults?
  private var observation: NativeDefaultsObservation?
  private var action: (() -> Void)?
  /// Creates an idle defaults monitor.
  public override init() { super.init() }
  /// Refreshes a settings reader when the observed store changes.
  public func watch(_ defaults: UserDefaults, action: @escaping () -> Void) {
    self.action = action
    guard defaults !== store else { return }
    store = defaults
    observation = NativeDefaultsObservation(defaults) { [weak self] in self?.action?() }
  }
}

extension UserDefaults {
  func setting(_ key: String, default fallback: Bool) -> NativeValue<Bool> {
    NativeValue({ self.object(forKey: key) as? Bool ?? fallback }, { self.set($0, forKey: key) })
  }
  func setting<Value: RawRepresentable & Sendable>(_ key: String, default fallback: Value)
    -> NativeValue<Value>
  where Value.RawValue == String {
    NativeValue(
      { self.string(forKey: key).flatMap(Value.init(rawValue:)) ?? fallback },
      { self.set($0.rawValue, forKey: key) })
  }
}

protocol SettingsPane: SettingsContent {
  static func controls(_ input: NativeValue<Self>, in context: NativeViewContext) -> NativeView
  func refresh(_ view: NativeView) -> Bool
}
extension SettingsPane {
  func makeView(in context: NativeViewContext) -> NativeView {
    ContentFormHost(self) { Self.controls($0, in: context) }
  }
  func refresh(_ view: NativeView) -> Bool {
    guard let form = view as? ContentFormHost<Self> else { return false }
    form.input.value = self
    return true
  }
}

final class SettingsSubmit: NativeSlot {
  let button: ContentAction
  private let enabled = NativeObservation()
  private let isValid: @MainActor () -> Bool
  private let action: () -> Void
  init(
    _ title: String, id: String? = nil, primary: Bool = false, in ctx: NativeViewContext,
    enabled: @escaping @MainActor () -> Bool, action: @escaping () -> Void
  ) {
    (isValid, self.action, button) = (
      { ctx.isEnabled && enabled() }, action, ContentAction(title, in: ctx) {}
    )
    super.init(frame: .zero)
    (button.invoke, content) = ({ [weak self] in self?.submit() }, button)
    button.identify(id)
    if primary { button.applyPrimarySubmit(in: ctx) }
    self.enabled.bind(isValid, update: { [weak button] in button?.isEnabled = $0 })
  }
  func submit() { if isValid() { action() } }
}

extension NativeViewContext {
  func group(footer: String? = nil, empty: String? = nil, _ rows: [NativeView]) -> NativeStack {
    group(nil, footer: footer, empty: empty, rows)
  }
  func group(
    _ title: String?, footer: String? = nil, empty: String? = nil, _ rows: [NativeView]
  ) -> NativeStack {
    let items = rows.isEmpty ? (empty.map { [formDetail($0)] } ?? []) : rows
    return settingsGroup(title, footer: footer, in: self, rows: items)
  }
  func caption(_ title: String, detail: String? = nil) -> NativeView {
    let label = contentLabel(title, font: font(.body))
    return detail.map { vStack(2, [label, formDetail($0)]) } ?? label
  }
  func errorView(_ text: String) -> NativeView {
    contentCaption(
      text, symbol: "exclamationmark.triangle.fill", in: self, color: .systemRed, selectable: true)
  }
  func noticeView(_ text: String) -> NativeView {
    contentCaption(text, symbol: "checkmark.circle.fill", in: self, color: .systemGreen)
  }
  func warningView(_ text: String, filled: Bool = false) -> NativeView {
    contentCaption(
      text, symbol: filled ? "exclamationmark.triangle.fill" : "exclamationmark.triangle", in: self,
      color: .systemOrange)
  }
  func bar(_ buttons: [NativeView], leading: NativeView? = nil) -> NativeView {
    settingsRow(leading ?? NativeSlot(frame: .zero), trailing: buttons, spacing: 10)
  }
  func cancelButton(_ title: String = "Cancel", action: (@MainActor () -> Void)? = nil)
    -> ContentAction
  {
    let cancel = ContentAction(title, in: self, action: action ?? dismiss)
    cancel.applyCancelKey()
    return cancel
  }
  func backButton(_ title: String, id: String? = nil, action: @escaping @MainActor () -> Void)
    -> ContentAction
  { actionButton(title, symbol: "chevron.backward", id: id, action: action) }
  func actionButton(
    _ title: String, symbol: String? = nil, iconOnly: Bool = false, id: String? = nil,
    enabled: Bool = true, tint: NativeColor? = nil, help: String? = nil,
    action: @escaping @MainActor () -> Void
  ) -> ContentAction {
    let btn = ContentAction(title, symbol: symbol, iconOnly: iconOnly, in: self, action: action)
    if let id { btn.identify(id) }
    btn.isEnabled = isEnabled && enabled
    if let tint { btn.setTintColor(tint) }
    if let help { btn.explain(help) }
    return btn
  }
  func submitButton(
    _ title: String, id: String? = nil, primary: Bool = false,
    enabled: @escaping @MainActor () -> Bool = { true }, action: @escaping () -> Void
  ) -> SettingsSubmit {
    SettingsSubmit(title, id: id, primary: primary, in: self, enabled: enabled, action: action)
  }
  func switchRow(
    _ title: LocalizedStringResource, detail: LocalizedStringResource = "", id: String,
    isOn: NativeValue<Bool>, enabled: Bool = true
  ) -> SettingsSwitchView {
    SettingsSwitchRow(title: title, detail: detail, identifier: id, isOn: isOn)
      .makeView(in: setting(\.isEnabled, isEnabled && enabled))
  }
  func listLink(
    _ title: String, symbol: String, detail: String? = nil, id: String, iconSize: CGFloat? = nil,
    action: @escaping @MainActor () -> Void
  ) -> PressableContent {
    let icon = contentIcon(symbol, color: iconSize == nil ? .secondaryText : .primaryText)
    let lead: NativeView = iconSize.map { SizedContent(icon, width: $0) } ?? icon
    let line = settingsRow(
      leading: lead, caption(title, detail: detail?.nilIfEmpty),
      trailing: [contentIcon("chevron.forward", size: 13)], spacing: iconSize == nil ? 8 : 10)
    let btn = PressableContent(line, label: title, in: self, action: action)
    btn.button.identify(id)
    return btn
  }
  func scrollPage(_ views: [NativeView], spacing: CGFloat = 16, inset: CGFloat = 16)
    -> NativeScrollPane
  { NativeScrollPane(content: vStack(spacing, insets: ContentInsets(inset), views)) }
  func sheetLayout(
    heading: NativeView, id: String? = nil, spacing: CGFloat = 12,
    body: NativeView, footer: NativeView
  ) -> NativeStack {
    let page = NativeStack(spacing: spacing, insets: ContentInsets(16))
    if let id { page.identify(id) }
    page.append(heading)
    page.append(NativeScrollPane(content: body), share: 1)
    page.append(footer)
    return page
  }
  func spinner(_ active: NativeValue<Bool>) -> NativeView {
    ObservedContent({ active.value }, { $0 ? NativeSpinner(size: .small) : nil })
  }
  func fieldRow(
    _ title: String, placeholder: String? = nil, text: NativeValue<String>,
    secure: Bool = false, id: String? = nil
  ) -> NativeView {
    let field = ContentField(placeholder ?? title, text: text, secure: secure, in: self)
    field.field.configureAccessibility(id: id, label: title)
    field.setEditable(isEnabled)
    let line = NativeStack(.horizontal, spacing: 8, alignment: .center)
    line.append(caption(title), share: 1)
    line.append(field, share: 2)
    return line
  }
  func choiceRow<Value: Equatable>(
    _ label: String, detail: String? = nil, id: String, selection: NativeValue<Value>,
    segmented: Bool = false, showsLabel: Bool = true, choices: [Value], title: (Value) -> String
  ) -> NativeView {
    settingsForm(in: self) {
      [
        $0.choice(
          label, detail: detail, identifier: id, selection: selection, segmented: segmented,
          showsLabel: showsLabel, choices: choices, title: title)
      ]
    }
  }
}

struct SettingsSwitchRow {
  let title: LocalizedStringResource
  let detail: LocalizedStringResource
  let identifier: String
  @NativeValue var isOn: Bool
  func makeView(in context: NativeViewContext = .init()) -> SettingsSwitchView {
    let view = SettingsSwitchView(frame: .zero)
    view.apply(self, in: context)
    return view
  }
}

final class SettingsSwitchView: NativeLayoutView {
  let toggle = NativeToggle()
  private var row: SettingsSwitchRow?
  private var text = NSAttributedString(string: "")
  private var style: TextStyle?
  private var measurement: (width: CGFloat, height: CGFloat)?
  private var reveal: NativeSettingsRowReveal?
  private var highlight: NativeColor?
  @objc var drawnText: String { text.string }
  private struct TextStyle: Equatable {
    let title: String
    let detail: String
    let bodyFont: NativeFont
    let detailFont: NativeFont
    let rtl: Bool
    init(_ row: SettingsSwitchRow, in env: NativeViewContext) {
      var (titleRes, detailRes) = (row.title, row.detail)
      (titleRes.locale, detailRes.locale) = (env.locale, env.locale)
      let weight: NativeFontWeight? = env.legibilityWeight == .bold ? .semibold : nil
      (title, detail, bodyFont, detailFont, rtl) = (
        String(localized: titleRes), String(localized: detailRes),
        env.font(.body, weight: weight), env.font(.subheadline, weight: weight), env.isRightToLeft
      )
    }
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(toggle)
    toggle.onChange = { [weak self] in self?.row?.isOn = $0 }
    makeTransparentDrawing(redraw: true)
    setAccessibleElements([toggle])
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize { size(at: limit.width) }

  func apply(_ row: SettingsSwitchRow, in env: NativeViewContext) {
    if self.row?.identifier != row.identifier {
      toggle.identify(row.identifier)
      reveal = NativeSettingsRowReveal(row.identifier, row: self, control: toggle)
    }
    (self.row, toggle.isEnabled) = (row, env.isEnabled)
    if toggle.isOn != row.isOn { toggle.isOn = row.isOn }
    let fill = reveal?.update(in: env)
    if highlight != fill {
      highlight = fill
      setNeedsRedraw()
    }
    let next = TextStyle(row, in: env)
    guard style != next else { return }
    style = next
    let para = NSMutableParagraphStyle()
    (para.alignment, para.lineBreakMode) = (next.rtl ? .right : .left, .byWordWrapping)
    func part(_ str: String, _ font: NativeFont, _ color: NativeColor) -> NSAttributedString {
      NSAttributedString(
        string: str, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: para])
    }
    let label = NSMutableAttributedString(
      attributedString: part(
        next.detail.isEmpty ? next.title : next.title + "\n", next.bodyFont, .primaryText))
    label.append(part(next.detail, next.detailFont, .secondaryText))
    (text, measurement) = (label, nil)
    invalidateIntrinsicContentSize()
    toggle.configureAccessibility(label: next.title, help: next.detail)
    setNeedsRedraw()
    requestLayout()
  }

  private var switchSize: CGSize { toggle.contentSizeThatFits() }
  private var switchSpace: CGFloat { switchSize.width + 12 }
  private func textHeight(at width: CGFloat) -> CGFloat {
    if let measurement, measurement.width == width { return measurement.height }
    let limit = CGSize(width: max(1, width - switchSpace), height: .greatestFiniteMagnitude)
    let height = ceil(
      text.boundingRect(
        with: limit, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil
      ).height)
    measurement = (width, height)
    return height
  }
  func size(at proposal: CGFloat?) -> CGSize {
    let width =
      proposal.flatMap { $0.isFinite ? max(0, $0) : nil } ?? ceil(text.size().width) + switchSpace
    return CGSize(
      width: width,
      height: max(max(platformValue(mac: 0, ios: 44), switchSize.height), textHeight(at: width)))
  }
  override func arrange(in rect: CGRect) {
    let size = switchSize
    toggle.place(
      x: style?.rtl == true ? 0 : max(0, rect.width - size.width),
      y: floor((rect.height - size.height) / 2), width: size.width, height: size.height)
  }

  #if os(macOS)
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      reveal?.revealIfMounted()
    }
    override func mouseUp(with event: NSEvent) {
      if toggle.isEnabled && bounds.contains(convert(event.locationInWindow, from: nil)) {
        toggle.performClick(nil)
      }
    }
  #else
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
      super.touchesEnded(touches, with: event)
      if toggle.isEnabled, let touch = touches.first, bounds.contains(touch.location(in: self)) {
        toggle.setOn(!toggle.isOn, animated: true)
        toggle.sendActions(for: .valueChanged)
      }
    }
  #endif

  override func draw(_ rect: CGRect) {
    if let highlight, bounds.width > 0, bounds.height > 0, let ctx = currentDrawingContext() {
      let radius = min(6, bounds.width / 2, bounds.height / 2)
      ctx.setFillColor(highlight.cgColor)
      ctx.addPath(
        unsafe CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius, transform: nil))
      ctx.fillPath()
    }
    let height = textHeight(at: bounds.width)
    let frame = CGRect(
      x: style?.rtl == true ? switchSpace : 0, y: floor((bounds.height - height) / 2),
      width: max(0, bounds.width - switchSpace), height: height)
    text.draw(with: frame, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
  }
}

struct CopyCommandButton: SettingsContent {
  let command: String
  func makeView(in ctx: NativeViewContext = .init()) -> NativeView {
    let button = contentCopy(command, label: command, showsLabel: true, in: ctx)
    button.identify("harness-setup-command")
    button.explain("Copy command")
    button.applyCodeStyle(Theme.codeFont)
    let copy = button.invoke
    button.invoke = { [weak button] in
      copy()
      button?.explain("Copied")
      button?.setPresentation(symbol: "checkmark")
    }
    return button
  }
}
