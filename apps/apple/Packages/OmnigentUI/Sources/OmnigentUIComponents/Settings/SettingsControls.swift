public import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// A stable column whose controls follow observable values and changes from other windows.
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
    let choice = SettingsChoice(choices.map(title), segmented: segmented) { index in
      if choices.indices.contains(index) { selection.value = choices[index] }
    }
    choice.control.identify(identifier)
    choice.control.describeContent(label)
    choice.control.explain(detail)
    onUpdate { context in
      choice.control.isEnabled = context.isEnabled
      if let index = choices.firstIndex(of: selection.value) { choice.show(index) }
    }
    if !showsLabel { return choice }
    return ContentPair(context.settingsCaption(label, detail: detail), choice)
  }

  func pointSize(
    _ label: String, identifier: String, value: NativeValue<Double>,
    range: ClosedRange<Double>, showsLabel: Bool = true
  ) -> NativeView {
    let size = SettingsPointSize(value: value, range: range, in: context)
    size.stepper.identify(identifier)
    size.stepper.describeContent(label)
    onUpdate { context in size.update(in: context) }
    if !showsLabel { return size }
    return ContentPair(context.settingsCaption(label), size)
  }
}

extension NativeViewContext {
  func settingsCaption(_ title: String, detail: String? = nil) -> NativeView {
    let label = contentLabel(title, font: font(.body))
    guard let detail else { return label }
    return NativeStack(spacing: 2, views: [label, formDetail(detail)])
  }
}

private final class SettingsChoice: NativeSlot {
  private let select: (Int) -> Void
  #if os(macOS)
    let control: NSControl
  #else
    let control: UIControl
    private let titles: [String]
    private var selected: Int?
  #endif

  init(_ titles: [String], segmented: Bool, select: @escaping (Int) -> Void) {
    self.select = select
    #if os(macOS)
      if segmented {
        control = NSSegmentedControl(
          labels: titles, trackingMode: .selectOne, target: nil, action: nil)
      } else {
        let popUp = NSPopUpButton(frame: .zero, pullsDown: false)
        popUp.addItems(withTitles: titles)
        control = popUp
      }
      super.init(frame: .zero)
      control.target = self
      control.action = #selector(changed)
      if let popUp = control as? NSPopUpButton {
        for (index, item) in popUp.itemArray.enumerated() {
          item.tag = index
          item.target = self
          item.action = #selector(pick(_:))
        }
      }
    #else
      self.titles = titles
      control = segmented ? UISegmentedControl(items: titles) : UIButton(configuration: .plain())
      super.init(frame: .zero)
      control.addTarget(self, action: #selector(changed), for: .valueChanged)
      (control as? UIButton)?.showsMenuAsPrimaryAction = true
    #endif
    content = control
  }

  #if os(macOS)
    @objc private func pick(_ item: NSMenuItem) {
      guard control.isEnabled, let popup = control as? NSPopUpButton else { return }
      popup.selectItem(at: item.tag)
      select(item.tag)
    }
  #endif

  @objc private func changed() {
    #if os(macOS)
      if let segment = control as? NSSegmentedControl { select(segment.selectedSegment) }
      if let popup = control as? NSPopUpButton { select(popup.indexOfSelectedItem) }
    #else
      if let segment = control as? UISegmentedControl { select(segment.selectedSegmentIndex) }
    #endif
  }

  func show(_ index: Int) {
    #if os(macOS)
      if let segment = control as? NSSegmentedControl, segment.selectedSegment != index {
        segment.selectedSegment = index
      } else if let popup = control as? NSPopUpButton, popup.indexOfSelectedItem != index {
        popup.selectItem(at: index)
      }
    #else
      if let segment = control as? UISegmentedControl {
        segment.selectedSegmentIndex = index
      } else if let button = control as? UIButton, selected != index {
        selected = index
        button.configuration?.title = titles[index]
        button.configuration?.image = UIImage(systemName: "chevron.up.chevron.down")
        button.configuration?.imagePlacement = .trailing
        button.configuration?.imagePadding = 6
        button.menu = UIMenu(
          children: titles.enumerated().map { position, title in
            UIAction(title: title, state: position == index ? .on : .off) { [weak self] _ in
              self?.select(position)
            }
          })
      }
    #endif
  }
}

private final class SettingsPointSize: NativeSlot {
  private let value: NativeValue<Double>
  private let label: ContentLabel
  #if os(macOS)
    let stepper = NSStepper()
  #else
    let stepper = UIStepper()
  #endif

  init(value: NativeValue<Double>, range: ClosedRange<Double>, in context: NativeViewContext) {
    self.value = value
    label = contentLabel(
      "",
      font: .monospacedDigitSystemFont(
        ofSize: context.font(.body).pointSize,
        weight: .regular), lines: 1)
    super.init(frame: .zero)
    content = NativeStack(.horizontal, spacing: 6, views: [label, stepper])
    #if os(macOS)
      stepper.minValue = range.lowerBound
      stepper.maxValue = range.upperBound
      stepper.increment = 1
      stepper.target = self
      stepper.action = #selector(changed)
    #else
      stepper.minimumValue = range.lowerBound
      stepper.maximumValue = range.upperBound
      stepper.stepValue = 1
      stepper.addTarget(self, action: #selector(changed), for: .valueChanged)
    #endif
  }

  @objc private func changed() {
    #if os(macOS)
      value.value = stepper.doubleValue
    #else
      value.value = stepper.value
    #endif
    label.setContent("\(Int(value.value)) pt")
  }

  func update(in context: NativeViewContext) {
    stepper.isEnabled = context.isEnabled
    #if os(macOS)
      stepper.doubleValue = value.value
    #else
      stepper.value = value.value
    #endif
    label.setContent("\(Int(value.value)) pt")
  }
}

// MARK: - SettingsGroup

/// A form section that can be embedded in the desktop column or the phone's scrolling document.
func settingsGroup(
  _ title: String? = nil, footer: String? = nil, in context: NativeViewContext,
  rows: [NativeView]
) -> NativeStack {
  let group = NativeStack(spacing: Theme.Spacing.small)
  if let title, !title.isEmpty {
    group.append(context.formHeading(title))
  }
  let controls = NativeStack(spacing: 10, insets: ContentInsets(10))
  controls.backdrop = ThemeBackdrop(.card(), in: context, radius: Theme.Radius.medium)
  for (index, row) in rows.enumerated() {
    if index != 0 { controls.append(contentDivider(), fixed: 1) }
    controls.append(row)
  }
  group.append(controls)
  if let footer, !footer.isEmpty {
    group.append(context.formDetail(footer))
  }
  return group
}

/// Reacts to settings written in other windows without replacing focused controls.
public final class SettingsDefaultsMonitor: NSObject {
  public override init() { super.init() }

  private var store: UserDefaults?
  private var action: (() -> Void)?

  /// Refreshes a settings reader when the observed store changes.
  public func watch(_ defaults: UserDefaults, action: @escaping () -> Void) {
    self.action = action
    guard defaults !== store else { return }
    store = defaults
    NotificationCenter.default.removeObserver(
      self, name: UserDefaults.didChangeNotification,
      object: nil)
    NotificationCenter.default.addObserver(
      self, selector: #selector(refresh),
      name: UserDefaults.didChangeNotification, object: defaults)
  }

  @objc nonisolated private func refresh() {
    Task { @MainActor [weak self] in self?.action?() }
  }
}

extension UserDefaults {
  func setting(_ key: String, default fallback: Bool) -> NativeValue<Bool> {
    NativeValue(
      get: { self.object(forKey: key) as? Bool ?? fallback },
      set: { self.set($0, forKey: key) })
  }

  func setting<Value: RawRepresentable & Sendable>(_ key: String, default fallback: Value)
    -> NativeValue<
      Value
    >
  where Value.RawValue == String {
    NativeValue(
      get: { self.string(forKey: key).flatMap(Value.init(rawValue:)) ?? fallback },
      set: { self.set($0.rawValue, forKey: key) })
  }
}

// MARK: - SettingsPane

/// The server can publish new values while a field is being edited or a sheet is open.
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

/// The same validity check serves the default button and Return in a text field.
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
    self.isValid = { context.isEnabled && enabled() }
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
    self.enabled.bind(isValid) { [weak button] in button?.isEnabled = $0 }
  }

  func submit() {
    if isValid() { action() }
  }
}

extension NativeViewContext {
  func settingsError(_ text: String) -> NativeView {
    contentCaption(
      text, symbol: "exclamationmark.triangle.fill", in: self,
      color: .systemRed, selectable: true)
  }

  func settingsActions(_ buttons: [NativeView], leading: NativeView? = nil) -> NativeView {
    let bar = NativeStack(.horizontal, spacing: 10, alignment: .center)
    bar.append(leading ?? NativeSlot(frame: .zero), share: 1)
    for button in buttons { bar.append(button) }
    return bar
  }

  func settingsCancel() -> ContentAction {
    let cancel = ContentAction("Cancel", in: self) { dismiss() }
    #if os(macOS)
      cancel.keyEquivalent = "\u{1B}"
    #endif
    return cancel
  }

  func settingsProgress(_ active: NativeValue<Bool>) -> NativeView {
    ObservedContent(
      reading: { active.value },
      render: { working in
        guard working else { return nil }
        #if os(macOS)
          let spinner = NSProgressIndicator()
          spinner.style = .spinning
          spinner.controlSize = .small
          spinner.startAnimation(nil)
        #else
          let spinner = UIActivityIndicatorView(style: .medium)
          spinner.startAnimating()
        #endif
        return spinner
      })
  }
}

extension NativeViewContext {
  func settingsField(
    _ title: String, placeholder: String? = nil,
    text: NativeValue<String>, secure: Bool = false, identifier: String? = nil
  ) -> NativeView {
    let field = ContentField(placeholder ?? title, text: text, secure: secure, in: self)
    field.field.describeContent(title)
    field.field.identify(identifier)
    field.setEditable(isEnabled)
    let line = NativeStack(.horizontal, spacing: 8, alignment: .center)
    line.append(settingsCaption(title), share: 1)
    line.append(field, share: 2)
    return line
  }

  func settingsMenu(_ title: String, entries: @escaping @MainActor () -> [TabMenuEntry])
    -> NativeView
  {
    #if os(macOS)
      let button = MacDeferredMenuButton(frame: .zero, pullsDown: true)
      button.addItem(withTitle: title)
      button.entries = entries
      button.isEnabled = isEnabled
      return button
    #else
      return contentMenu(title, symbol: "chevron.down", iconOnly: false, in: self, entries: entries)
    #endif
  }
}

// MARK: - SettingsSwitchRow

#if os(macOS)
  typealias SettingsSwitchBase = NSView
  typealias SettingsToggle = NSSwitch
#else
  typealias SettingsSwitchBase = UIView
  typealias SettingsToggle = UISwitch
#endif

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

final class SettingsSwitchView: SettingsSwitchBase, NativeMeasuring {
  func preferredSize(in limit: ControlSizeLimit) -> CGSize { size(at: limit.width) }
  override var intrinsicContentSize: CGSize { size(at: bounds.width > 0 ? bounds.width : nil) }

  let toggle = SettingsToggle(frame: .zero)
  private var row: SettingsSwitchRow?
  private var text = NSAttributedString(string: "")
  private var style: TextStyle?
  private var measurement: (width: CGFloat, height: CGFloat)?
  #if os(macOS)
    private var reveal: AppKitSettingsRow?
    private var highlight: NSColor?
    override var isFlipped: Bool { true }
    @objc var drawnText: String { text.string }
  #endif

  private struct TextStyle: Equatable {
    let title: String
    let detail: String
    let bodyFont: PlatformFont
    let detailFont: PlatformFont
    let primary: PlatformColor
    let secondary: PlatformColor
    let rtl: Bool

    init(_ row: SettingsSwitchRow, in environment: NativeViewContext) {
      var titleResource = row.title
      var detailResource = row.detail
      titleResource.locale = environment.locale
      detailResource.locale = environment.locale
      title = String(localized: titleResource)
      detail = String(localized: detailResource)
      let body = environment.font(.body)
      let caption = environment.font(.subheadline)
      bodyFont =
        environment.legibilityWeight == .bold
        ? .systemFont(ofSize: body.pointSize, weight: .semibold) : body
      detailFont =
        environment.legibilityWeight == .bold
        ? .systemFont(ofSize: caption.pointSize, weight: .semibold) : caption
      primary = .primaryText
      secondary = .secondaryText
      rtl = environment.layoutDirection == .rightToLeft
    }
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(toggle)
    #if os(macOS)
      toggle.target = self
      toggle.action = #selector(changed)
      setAccessibilityChildren([toggle])
    #else
      isOpaque = false
      contentMode = .redraw
      accessibilityElements = [toggle]
      toggle.addTarget(self, action: #selector(changed), for: .valueChanged)
    #endif
  }

  required init?(coder: NSCoder) { nil }

  func apply(_ row: SettingsSwitchRow, in environment: NativeViewContext) {
    if self.row?.identifier != row.identifier {
      #if os(macOS)
        toggle.setAccessibilityIdentifier(row.identifier)
        reveal = AppKitSettingsRow(row.identifier, row: self, control: toggle)
      #else
        toggle.accessibilityIdentifier = row.identifier
      #endif
    }
    self.row = row
    toggle.isEnabled = environment.isEnabled
    #if os(macOS)
      if (toggle.state == .on) != row.isOn { toggle.state = row.isOn ? .on : .off }
      let fill = reveal?.update(in: environment)
      if highlight != fill {
        highlight = fill
        needsDisplay = true
      }
    #else
      if toggle.isOn != row.isOn { toggle.setOn(row.isOn, animated: false) }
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
        .font: next.bodyFont, .foregroundColor: next.primary, .paragraphStyle: paragraph,
      ])
    label.append(
      NSAttributedString(
        string: next.detail,
        attributes: [
          .font: next.detailFont, .foregroundColor: next.secondary, .paragraphStyle: paragraph,
        ]))
    text = label
    measurement = nil
    invalidateIntrinsicContentSize()
    #if os(macOS)
      toggle.setAccessibilityLabel(next.title)
      toggle.setAccessibilityHelp(next.detail)
      needsDisplay = true
      needsLayout = true
    #else
      toggle.accessibilityLabel = next.title
      toggle.accessibilityHint = next.detail
      setNeedsDisplay()
      setNeedsLayout()
    #endif
  }

  @objc private func changed() {
    #if os(macOS)
      row?.isOn = toggle.state == .on
    #else
      row?.isOn = toggle.isOn
    #endif
  }

  private var switchSize: CGSize {
    #if os(macOS)
      toggle.intrinsicContentSize
    #else
      toggle.sizeThatFits(.zero)
    #endif
  }
  private var switchSpace: CGFloat { switchSize.width + 12 }

  private func textHeight(at width: CGFloat) -> CGFloat {
    if let measurement, measurement.width == width { return measurement.height }
    let limit = CGSize(width: max(1, width - switchSpace), height: .greatestFiniteMagnitude)
    let height = ceil(
      text.boundingRect(
        with: limit,
        options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil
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

  private func placeSwitch() {
    let size = switchSize
    let originX = style?.rtl == true ? 0 : max(0, bounds.width - size.width)
    let frame = CGRect(
      origin: CGPoint(x: originX, y: floor((bounds.height - size.height) / 2)), size: size)
    if toggle.frame != frame { toggle.frame = frame }
  }

  #if os(macOS)
    override func layout() {
      super.layout()
      placeSwitch()
    }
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
    override func layoutSubviews() {
      super.layoutSubviews()
      placeSwitch()
    }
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

/// A command to run on the host. The copy action keeps the command visible.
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
      #if os(macOS)
        button?.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)
      #else
        button?.configuration?.image = UIImage(systemName: "checkmark")
      #endif
    }
    return button
  }
}
