import AppKit
import OmnigentPlatform

/// The menu bar's service controls, bound to Settings' local-only host actions.
struct LocalServiceSettings {
  let title: String.LocalizationValue
  let tone: LocalServiceTone
  let summary: String
  let startTitle: String.LocalizationValue
  let canStart: Bool
  let canStop: Bool
  let start: () -> Void
  let stop: () -> Void

  var content: NativeSettingsContent {
    NativeSettingsContent(
      reuseID: String(localized: title), makeView: { ServiceRow(title: title) },
      update: { row, environment in
        row.apply(
          tone: tone, summary: summary, startTitle: startTitle, canStart: canStart, canStop: canStop
        )
        row.button.isEnabled = environment.isEnabled && (canStart || canStop)
        row.button.invoke = canStop ? stop : start
        row.button.setAccessibilityHelp(String(localized: title, locale: environment.locale))
      },
      height: { row, width in row.height(at: width) }
    )
  }
}

/// The editable port and on/off preferences keep their field editor as status rows change.
final class LocalPreferenceRow: NSView, NSTextFieldDelegate {
  private let label = NSTextField(wrappingLabelWithString: "")
  private let control: NSControl
  private var toggle: NativeValue<Bool>?
  private var preferences: LocalServerPreferences?
  private var search: AppKitSettingsRow?
  private var highlight: NSColor?
  private var rtl = false
  private var locale = Locale.current
  override var isFlipped: Bool { true }

  static func toggle(
    _ title: String.LocalizationValue, _ value: NativeValue<Bool>, anchor: String? = nil
  ) -> NativeSettingsContent {
    NativeSettingsContent(
      reuseID: String(localized: title),
      makeView: { LocalPreferenceRow(NSSwitch(), anchor: anchor) },
      update: { row, environment in
        row.toggle = value
        row.apply(title, in: environment)
        if let button = row.control as? NSSwitch, (button.state == .on) != value.wrappedValue {
          button.state = value.wrappedValue ? .on : .off
        }
      },
      height: { row, width in row.height(at: width) }
    )
  }

  static func port(_ preferences: LocalServerPreferences) -> NativeSettingsContent {
    NativeSettingsContent(
      reuseID: "port", makeView: { LocalPreferenceRow(NSTextField(), anchor: nil) },
      update: { row, environment in
        row.preferences = preferences
        row.apply("Port", in: environment)
        if row.control.currentEditor() == nil { row.showPort() }
      },
      height: { row, width in row.height(at: width) }
    )
  }

  private init(_ control: NSControl, anchor: String?) {
    self.control = control
    super.init(frame: .zero)
    addSubview(label)
    addSubview(control)
    label.setAccessibilityElement(false)
    if let field = control as? NSTextField {
      field.delegate = self
    } else {
      control.target = self
      control.action = #selector(changed)
    }
    if let anchor {
      control.setAccessibilityIdentifier(anchor)
      search = AppKitSettingsRow(anchor, row: self, control: control)
    }
  }

  required init?(coder: NSCoder) { nil }

  private func apply(_ title: String.LocalizationValue, in environment: NativeViewContext) {
    locale = environment.locale
    rtl = environment.isRightToLeft
    label.stringValue = String(localized: title, locale: locale)
    label.font = .preferredFont(forTextStyle: .body)
    label.alignment = rtl ? .right : .left
    control.setAccessibilityLabel(label.stringValue)
    control.isEnabled = environment.isEnabled
    highlight = search?.update(in: environment)
    needsDisplay = true
    needsLayout = true
  }

  @objc private func changed(_ sender: NSSwitch) {
    toggle?.wrappedValue = sender.state == .on
  }

  private var format: IntegerFormatStyle<Int> { .number.grouping(.never).locale(locale) }

  private func showPort() {
    if let current = preferences?.port { control.stringValue = current.formatted(format) }
  }

  func controlTextDidEndEditing(_ notification: Notification) {
    // Removing the field for Automatic can end an edit after the port was cleared.
    guard let preferences, let previous = preferences.port else { return }
    if let next = try? Int(control.stringValue, format: format, lenient: false),
      (1...65_535).contains(next), next != previous
    {
      preferences.port = next
    }
    showPort()
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    search?.revealIfMounted()
  }

  private var controlWidth: CGFloat {
    control is NSTextField ? 90 : control.intrinsicContentSize.width
  }

  private func labelWidth(_ width: CGFloat) -> CGFloat {
    max(1, width - controlWidth - 12)
  }

  func height(at width: CGFloat) -> CGFloat {
    let rect = CGRect(x: 0, y: 0, width: labelWidth(width), height: .greatestFiniteMagnitude)
    return max(
      control.intrinsicContentSize.height, label.cell?.cellSize(forBounds: rect).height ?? 0)
  }

  override func layout() {
    super.layout()
    let width = labelWidth(bounds.width)
    label.frame = CGRect(
      x: rtl ? bounds.width - width : 0, y: 0, width: width, height: bounds.height)
    let height = control.intrinsicContentSize.height
    control.frame = CGRect(
      x: rtl ? 0 : bounds.width - controlWidth, y: floor(bounds.midY - height / 2),
      width: controlWidth, height: height)
  }

  override func draw(_ dirtyRect: NSRect) {
    if let highlight {
      highlight.setFill()
      NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
    }
  }

  override func mouseUp(with event: NSEvent) {
    if control.isEnabled, bounds.contains(convert(event.locationInWindow, from: nil)) {
      control.performClick(nil)
    }
  }
}

final class LocalServerNotice: NSView {
  private let label = NSTextField(wrappingLabelWithString: "")
  private let icon = NSImageView()
  private var rtl = false
  override var isFlipped: Bool { true }

  static func content(_ text: String, locked: Bool = false) -> NativeSettingsContent {
    NativeSettingsContent(
      makeView: { LocalServerNotice() },
      update: { row, environment in
        row.rtl = environment.isRightToLeft
        row.label.alignment = row.rtl ? .right : .left
        row.label.stringValue = text
        row.label.textColor = locked ? .labelColor : .secondaryLabelColor
        row.label.font =
          .preferredFont(forTextStyle: locked ? .body : .callout)
        row.icon.isHidden = !locked
        row.needsLayout = true
      }, height: { row, width in row.height(at: width) }
    )
  }

  private init() {
    super.init(frame: .zero)
    icon.image = NSImage(systemSymbolName: "lock.shield", accessibilityDescription: nil)
    icon.setAccessibilityElement(false)
    addSubview(icon)
    addSubview(label)
  }
  required init?(coder: NSCoder) { nil }

  private var inset: CGFloat { icon.isHidden ? 0 : 24 }

  private func height(at width: CGFloat) -> CGFloat {
    let rect = CGRect(x: 0, y: 0, width: max(1, width - inset), height: .greatestFiniteMagnitude)
    return max(16, label.cell?.cellSize(forBounds: rect).height ?? 0)
  }

  override func layout() {
    super.layout()
    icon.frame = CGRect(x: rtl ? bounds.width - 16 : 0, y: 0, width: 16, height: 16)
    label.frame = CGRect(
      x: rtl ? 0 : inset, y: 0, width: max(1, bounds.width - inset), height: bounds.height)
  }
}

/// Action groups wrap at narrow widths, keeping Refresh at the trailing edge.
final class LocalSettingsActions: NSView {
  struct Action {
    let title: String.LocalizationValue
    let help: String.LocalizationValue?
    let enabled: Bool
    let trailing: Bool
    let perform: () -> Void

    init(
      _ title: String.LocalizationValue, help: String.LocalizationValue? = nil,
      enabled: Bool = true, trailing: Bool = false, perform: @escaping () -> Void
    ) {
      self.title = title
      self.help = help
      self.enabled = enabled
      self.trailing = trailing
      self.perform = perform
    }
  }

  private var buttons: [PanelButton] = []
  private var trailing = false
  private var rtl = false
  override var isFlipped: Bool { true }

  static func content(_ actions: [Action]) -> NativeSettingsContent {
    NativeSettingsContent(
      reuseID: actions.first.map { String(localized: $0.title) },
      makeView: { LocalSettingsActions() },
      update: { row, environment in row.apply(actions, in: environment) },
      height: { row, width in row.height(at: width) }
    )
  }

  private func apply(_ actions: [Action], in environment: NativeViewContext) {
    rtl = environment.isRightToLeft
    trailing = actions.last?.trailing == true
    while buttons.count > actions.count { buttons.removeLast().removeFromSuperview() }
    for (index, action) in actions.enumerated() {
      if buttons.count == index {
        let button = PanelButton()
        button.target = button
        button.action = #selector(PanelButton.pressed)
        addSubview(button)
        buttons.append(button)
      }
      let button = buttons[index]
      button.title = String(localized: action.title, locale: environment.locale)
      button.setAccessibilityHelp(
        action.help.map { String(localized: $0, locale: environment.locale) })
      button.isEnabled = environment.isEnabled && action.enabled
      button.invoke = action.perform
    }
    needsLayout = true
  }

  private func height(at width: CGFloat, place: Bool = false) -> CGFloat {
    var leading: CGFloat = 0
    var top: CGFloat = 0
    var bottom: CGFloat = 0
    for button in buttons {
      let size = button.fittingSize
      if leading > 0 && leading + size.width > width {
        top = bottom + 6
        leading = 0
      }
      if trailing && button === buttons.last { leading = max(0, width - size.width) }
      if place {
        button.frame = CGRect(
          origin: CGPoint(x: rtl ? width - leading - size.width : leading, y: top), size: size)
      }
      leading += size.width + 8
      bottom = top + size.height
    }
    return bottom
  }

  override func layout() {
    super.layout()
    _ = height(at: bounds.width, place: true)
  }
}
