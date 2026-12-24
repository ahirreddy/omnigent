public import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

final class SettingsColumn: NativeSlot {
  let stack = NativeStack(spacing: Theme.Spacing.extraLarge)
  private let observation = NativeObservation()
  private let defaults = SettingsDefaultsMonitor()
  private var context: NativeViewContext
  private var updates: [(NativeViewContext) -> Void] = []

  init(in context: NativeViewContext) {
    self.context = context
    super.init(frame: .zero)
    content = stack
  }

  func onUpdate(_ update: @escaping (NativeViewContext) -> Void) { updates.append(update) }

  func apply(_ context: NativeViewContext) {
    self.context = context
    defaults.watch(context.settingsDefaults) { [weak self] in self?.refresh() }
    refresh()
  }

  private func refresh() {
    observation.observe { [weak self] in
      guard let self else { return }
      for update in updates { update(context) }
      stack.invalidateMeasurement()
    }
  }

  func toggle(
    _ label: LocalizedStringResource, detail: LocalizedStringResource = "",
    identifier: String, isOn: NativeValue<Bool>
  ) -> NativeView {
    let row = SettingsSwitchRow(title: label, detail: detail, identifier: identifier, isOn: isOn)
    let view = row.makeView(in: context)
    onUpdate { rowContext in view.apply(row, in: rowContext) }
    return view
  }

  func choice<Value: Equatable>(
    _ label: String, detail: String? = nil, identifier: String, selection: NativeValue<Value>,
    segmented: Bool = false, showsLabel: Bool = true, choices: [Value], title: (Value) -> String
  ) -> NativeView {
    let titles = choices.map(title)
    let control: NativeView
    if segmented {
      let segments = NativeSegments(label: label, id: identifier)
      segments.explain(detail)
      segments.show(titles, selected: choices.firstIndex(of: selection.value) ?? -1)
      segments.onSelect = { index in
        if choices.indices.contains(index) { selection.value = choices[index] }
      }
      onUpdate { context in
        segments.isEnabled = context.isEnabled
        if let index = choices.firstIndex(of: selection.value) {
          segments.show(titles, selected: index)
        }
      }
      control = segments
    } else {
      let items = titles.enumerated().map { index, name in
        NativeMenuItem(title: name, identifier: String(index))
      }
      let picker = NativeChoicePicker(
        items: items, selectedID: choices.firstIndex(of: selection.value).map(String.init),
        label: label, id: identifier
      ) { chosen in
        if let index = Int(chosen), choices.indices.contains(index) {
          selection.value = choices[index]
        }
      }
      picker.explain(detail)
      onUpdate { context in
        picker.isEnabled = context.isEnabled
        if let index = choices.firstIndex(of: selection.value) { picker.selectedID = String(index) }
      }
      control = picker
    }
    return showsLabel
      ? ContentPair(context.settingsCaption(label, detail: detail), control) : control
  }

  func pointSize(
    _ label: String, identifier: String, value: NativeValue<Double>,
    range: ClosedRange<Double>, showsLabel: Bool = true
  ) -> NativeView {
    let readout = NativeLabel(
      "\(Int(value.value)) pt", font: .monospacedDigit(size: context.font(.body).pointSize),
      lines: 1)
    let stepper = NativeStepper(
      value: value.value, range: range, step: 1, label: label, id: identifier
    ) { [weak readout] next in
      value.value = next
      readout?.value = "\(Int(next)) pt"
    }
    onUpdate { [weak readout] context in
      stepper.isEnabled = context.isEnabled
      stepper.value = value.value
      readout?.value = "\(Int(value.value)) pt"
    }
    let size = NativeStack(.horizontal, spacing: 6, views: [readout, stepper])
    return showsLabel ? ContentPair(context.settingsCaption(label), size) : size
  }
}

extension NativeViewContext {
  func settingsCaption(_ title: String, detail: String? = nil) -> NativeView {
    let label = contentLabel(title, font: font(.body))
    guard let detail else { return label }
    return NativeStack(spacing: 2, views: [label, formDetail(detail)])
  }
}

// MARK: - SettingsGroup

func settingsGroup(
  _ title: String? = nil, footer: String? = nil, in context: NativeViewContext,
  rows: [NativeView]
) -> NativeStack {
  let group = NativeStack(spacing: Theme.Spacing.small)
  if let title, !title.isEmpty { group.append(context.formHeading(title)) }
  let controls = NativeStack(spacing: 10, insets: ContentInsets(10))
  controls.backdrop = ThemeBackdrop(.card(), in: context, radius: Theme.Radius.medium)
  for (index, row) in rows.enumerated() {
    if index != 0 { controls.append(contentDivider(), fixed: 1) }
    controls.append(row)
  }
  group.append(controls)
  if let footer, !footer.isEmpty { group.append(context.formDetail(footer)) }
  return group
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
    NativeValue(
      get: { self.object(forKey: key) as? Bool ?? fallback },
      set: { self.set($0, forKey: key) })
  }

  func setting<Value: RawRepresentable & Sendable>(_ key: String, default fallback: Value)
    -> NativeValue<Value>
  where Value.RawValue == String {
    NativeValue(
      get: { self.string(forKey: key).flatMap(Value.init(rawValue:)) ?? fallback },
      set: { self.set($0.rawValue, forKey: key) })
  }
}

// MARK: - SettingsPane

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
    _ title: String, identifier: String? = nil, primary: Bool = false,
    in context: NativeViewContext, enabled: @escaping @MainActor () -> Bool,
    action: @escaping () -> Void
  ) {
    isValid = { context.isEnabled && enabled() }
    self.action = action
    button = ContentAction(title, in: context) {}
    super.init(frame: .zero)
    button.invoke = { [weak self] in self?.submit() }
    button.identify(identifier)
    if primary {
      #if os(macOS)
        button.isBordered = true
        button.bezelStyle = .rounded
        button.keyEquivalent = "\r"
      #else
        button.configuration?.baseForegroundColor = .white
        button.configuration?.background.backgroundColor = context.controlAccent
      #endif
    }
    content = button
    self.enabled.bind(isValid, update: { [weak button] in button?.isEnabled = $0 })
  }

  func submit() {
    if isValid() { action() }
  }
}

extension NativeViewContext {
  func settingsError(_ text: String) -> NativeView {
    contentCaption(
      text, symbol: "exclamationmark.triangle.fill", in: self, color: .systemRed, selectable: true)
  }

  func settingsActions(_ buttons: [NativeView], leading: NativeView? = nil) -> NativeView {
    let bar = NativeStack(.horizontal, spacing: 10, alignment: .center)
    bar.append(leading ?? NativeSlot(frame: .zero), share: 1)
    for button in buttons { bar.append(button) }
    return bar
  }

  func settingsCancel(_ title: String = "Cancel", action: (@MainActor () -> Void)? = nil)
    -> ContentAction
  {
    let cancel = ContentAction(title, in: self, action: action ?? dismiss)
    #if os(macOS)
      cancel.keyEquivalent = "\u{1B}"
    #endif
    return cancel
  }

  func settingsProgress(_ active: NativeValue<Bool>) -> NativeView {
    ObservedContent(
      reading: { active.value }, render: { $0 ? NativeSpinner(size: .small) : nil })
  }

  func settingsField(
    _ title: String, placeholder: String? = nil, text: NativeValue<String>,
    secure: Bool = false, identifier: String? = nil
  ) -> NativeView {
    let field = ContentField(placeholder ?? title, text: text, secure: secure, in: self)
    field.field.configureAccessibility(id: identifier, label: title)
    field.setEditable(isEnabled)
    let line = NativeStack(.horizontal, spacing: 8, alignment: .center)
    line.append(settingsCaption(title), share: 1)
    line.append(field, share: 2)
    return line
  }

  func settingsChoice<Value: Equatable>(
    _ label: String, detail: String? = nil, identifier: String, selection: NativeValue<Value>,
    segmented: Bool = false, showsLabel: Bool = true, choices: [Value], title: (Value) -> String
  ) -> NativeView {
    let column = SettingsColumn(in: self)
    column.stack.append(
      column.choice(
        label, detail: detail, identifier: identifier, selection: selection, segmented: segmented,
        showsLabel: showsLabel, choices: choices, title: title))
    column.apply(self)
    return column
  }

  func settingsMenu(_ title: String, items: @escaping @MainActor () -> [NativeMenuItem])
    -> NativeView
  {
    let button = NativeMenuButton()
    #if os(macOS)
      button.show(title, symbol: "")
    #else
      button.show(title, symbol: "chevron.down")
    #endif
    button.items = items
    button.isEnabled = isEnabled
    return button
  }
}

// MARK: - SettingsSwitchRow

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
  #if os(macOS)
    private var reveal: AppKitSettingsRow?
    private var highlight: NSColor?
    @objc var drawnText: String { text.string }
  #endif

  private struct TextStyle: Equatable {
    let title: String
    let detail: String
    let bodyFont: NativeFont
    let detailFont: NativeFont
    let rtl: Bool

    init(_ row: SettingsSwitchRow, in environment: NativeViewContext) {
      var titleResource = row.title
      var detailResource = row.detail
      titleResource.locale = environment.locale
      detailResource.locale = environment.locale
      title = String(localized: titleResource)
      detail = String(localized: detailResource)
      let weight: NativeFontWeight? = environment.legibilityWeight == .bold ? .semibold : nil
      bodyFont = environment.font(.body, weight: weight)
      detailFont = environment.font(.subheadline, weight: weight)
      rtl = environment.isRightToLeft
    }
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(toggle)
    toggle.onChange = { [weak self] isOn in self?.row?.isOn = isOn }
    #if os(macOS)
      setAccessibilityChildren([toggle])
    #else
      isOpaque = false
      contentMode = .redraw
      accessibilityElements = [toggle]
    #endif
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize { size(at: limit.width) }

  func apply(_ row: SettingsSwitchRow, in environment: NativeViewContext) {
    if self.row?.identifier != row.identifier {
      toggle.identify(row.identifier)
      #if os(macOS)
        reveal = AppKitSettingsRow(row.identifier, row: self, control: toggle)
      #endif
    }
    self.row = row
    toggle.isEnabled = environment.isEnabled
    if toggle.isOn != row.isOn { toggle.isOn = row.isOn }
    #if os(macOS)
      let fill = reveal?.update(in: environment)
      if highlight != fill {
        highlight = fill
        setNeedsRedraw()
      }
    #endif
    updateText(TextStyle(row, in: environment))
  }

  private func updateText(_ next: TextStyle) {
    guard style != next else { return }
    style = next
    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = next.rtl ? .right : .left
    paragraph.lineBreakMode = .byWordWrapping
    let label = NSMutableAttributedString(
      string: next.detail.isEmpty ? next.title : next.title + "\n",
      attributes: [
        .font: next.bodyFont, .foregroundColor: NativeColor.primaryText,
        .paragraphStyle: paragraph,
      ])
    label.append(
      NSAttributedString(
        string: next.detail,
        attributes: [
          .font: next.detailFont, .foregroundColor: NativeColor.secondaryText,
          .paragraphStyle: paragraph,
        ]))
    text = label
    measurement = nil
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
      proposal.flatMap { $0.isFinite ? max(0, $0) : nil }
      ?? ceil(text.size().width) + switchSpace
    #if os(macOS)
      let minimum = switchSize.height
    #else
      let minimum = max(44, switchSize.height)
    #endif
    return CGSize(width: width, height: max(minimum, textHeight(at: width)))
  }

  override func arrange(in rect: CGRect) {
    let size = switchSize
    let originX = style?.rtl == true ? 0 : max(0, rect.width - size.width)
    toggle.place(
      x: originX, y: floor((rect.height - size.height) / 2), width: size.width, height: size.height)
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
    #if os(macOS)
      if let highlight {
        highlight.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
      }
    #endif
    let height = textHeight(at: bounds.width)
    let frame = CGRect(
      x: style?.rtl == true ? switchSpace : 0, y: floor((bounds.height - height) / 2),
      width: max(0, bounds.width - switchSpace), height: height)
    text.draw(with: frame, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
  }
}

// MARK: - CopyCommandButton

struct CopyCommandButton: SettingsContent {
  let command: String

  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let button = contentCopy(command, label: command, showsLabel: true, in: context)
    button.identify("harness-setup-command")
    button.explain("Copy command")
    let font = Theme.codeFont
    #if os(macOS)
      button.isBordered = true
      button.bezelStyle = .rounded
      button.font = font
    #else
      button.configuration?.titleTextAttributesTransformer = .init { attributes in
        var transformed = attributes
        transformed.font = font
        return transformed
      }
    #endif
    let copy = button.invoke
    button.invoke = { [weak button] in
      copy()
      button?.explain("Copied")
      button?.setPresentation(symbol: "checkmark")
    }
    return button
  }
}
