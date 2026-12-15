import AppKit
import OmnigentPlatform

/// The shortcut is available only while a signed-in server offers the floating panel.
struct FloatingPanelShortcutSection {
  let shortcut: FloatingPanelShortcut

  var section: DesktopSettingsSection {
    let control = NativeSettingsContent(
      reuseID: "settings.floating-panel",
      makeView: { FloatingShortcutControls() },
      update: { view, environment in view.apply(shortcut, in: environment) },
      height: { view, width in view.height(at: width) })
    return DesktopSettingsSection("Desktop app", rows: [control])
  }
}

final class FloatingShortcutControls: NSView {
  private let title = NSTextField(wrappingLabelWithString: "")
  private let badge = NSTextField(labelWithString: "")
  private let detail = NSTextField(wrappingLabelWithString: "")
  private let toggle = NSSwitch()
  private let shortcutLabel = NSTextField(wrappingLabelWithString: "")
  private let recorder = NSButton(title: "", target: nil, action: nil)
  private let refusal = NSTextField(wrappingLabelWithString: "")
  private let warning = NSImageView()
  private let problem = NSTextField(wrappingLabelWithString: "")
  private let suggestion = NSButton(title: "", target: nil, action: nil)
  private var shortcut: FloatingPanelShortcut?
  private var monitor: Any?
  private var locale = Locale.current
  private var rtl = false
  private var dividers: [CGFloat] = []
  override var isFlipped: Bool { true }

  init() {
    super.init(frame: .zero)
    for view in [
      title, badge, detail, toggle, shortcutLabel, recorder, refusal, warning, problem, suggestion,
    ] {
      addSubview(view)
    }
    for field in [badge, detail, refusal, problem] { field.textColor = .secondaryLabelColor }
    warning.image = NSImage(
      systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)
    warning.contentTintColor = .secondaryLabelColor
    warning.setAccessibilityElement(false)
    toggle.setAccessibilityIdentifier("settings.floating-panel")
    badge.setAccessibilityIdentifier("settings.floating-panel.system-wide")
    recorder.setAccessibilityIdentifier("settings.floating-panel.shortcut")
    problem.setAccessibilityIdentifier("settings.floating-panel.problem")
    suggestion.setAccessibilityIdentifier("settings.floating-panel.suggestion")
    toggle.target = self
    toggle.action = #selector(toggleShortcut)
    recorder.target = self
    recorder.action = #selector(toggleRecording)
    suggestion.target = self
    suggestion.action = #selector(useSuggestion)
  }

  required init?(coder: NSCoder) { nil }

  func apply(_ shortcut: FloatingPanelShortcut, in environment: NativeViewContext) {
    if self.shortcut !== shortcut { stop() }
    self.shortcut = shortcut
    locale = environment.locale
    rtl = environment.isRightToLeft
    title.stringValue = String(localized: "Open New Agent from anywhere", locale: locale)
    badge.stringValue = String(localized: "System-wide", locale: locale)
    detail.stringValue = String(
      localized:
        "A system-wide shortcut: it opens the New Agent panel from any app, even when Omnigent is in the background.",
      locale: locale)
    shortcutLabel.stringValue = String(localized: "Shortcut", locale: locale)
    toggle.setAccessibilityLabel(title.stringValue)
    toggle.setAccessibilityHelp(detail.stringValue)
    for control in [toggle, recorder, suggestion] { control.isEnabled = environment.isEnabled }
    for field in [title, badge, detail, shortcutLabel, refusal, problem] {
      field.alignment = rtl ? .right : .left
    }
    refusal.alignment = rtl ? .left : .right
    title.font = .preferredFont(forTextStyle: .body)
    shortcutLabel.font = title.font
    detail.font = .preferredFont(forTextStyle: .callout)
    problem.font = detail.font
    badge.font = .preferredFont(forTextStyle: .caption1)
    refusal.font = badge.font
    recorder.font = .monospacedDigitSystemFont(
      ofSize: NSFont.preferredFont(forTextStyle: .body).pointSize, weight: .regular)
    refresh()
  }

  private func refresh() {
    guard let shortcut else { return }
    let recording = shortcut.isRecording
    if case .chord(let chord) = shortcut.setting {
      toggle.state = .on
      recorder.title =
        recording ? String(localized: "Type a Shortcut…", locale: locale) : chord.displayText
      recorder.toolTip =
        recording
        ? String(localized: "Press Escape to cancel", locale: locale)
        : String(localized: "Click to record another shortcut", locale: locale)
      recorder.setAccessibilityLabel(
        recording
          ? String(localized: "Recording a shortcut", locale: locale)
          : String(localized: "Shortcut \(chord.displayText)", locale: locale))
    } else {
      toggle.state = .off
    }
    recorder.isHidden = toggle.state == .off
    if recorder.isHidden { stop() }
    shortcutLabel.isHidden = recorder.isHidden
    refusal.isHidden = monitor == nil || refusal.stringValue.isEmpty
    problem.stringValue = shortcut.problem ?? ""
    problem.isHidden = shortcut.problem == nil
    warning.isHidden = problem.isHidden
    if let candidate = shortcut.suggestion {
      suggestion.title = String(localized: "Use \(candidate.displayText) instead", locale: locale)
    }
    suggestion.isHidden = problem.isHidden || shortcut.suggestion == nil
    needsLayout = true
    unsafe superview?.needsLayout = true
  }

  @objc private func toggleShortcut() {
    shortcut?.setting = toggle.state == .on ? .chord(.newAgentPanelDefault) : .off
    stop()
    refresh()
  }

  @objc private func useSuggestion() {
    if let candidate = shortcut?.suggestion { shortcut?.setting = .chord(candidate) }
    refresh()
  }

  @objc private func toggleRecording() {
    guard let shortcut else { return }
    if monitor != nil {
      stop()
    } else if !shortcut.isRecording {
      refusal.stringValue = ""
      shortcut.isRecording = true
      monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
        self?.record(
          keyCode: event.keyCode, flags: event.modifierFlags,
          characters: event.charactersIgnoringModifiers)
        return nil
      }
    }
    refresh()
  }

  func record(keyCode: UInt16, flags: NSEvent.ModifierFlags, characters: String?) {
    guard monitor != nil else { return }
    if FloatingPanelController.isBareEscape(keyCode: keyCode, modifiers: flags) {
      stop()
    } else if let chord = HotKeyChord(keyCode: keyCode, flags: flags, characters: characters) {
      shortcut?.setting = .chord(chord)
      stop()
    } else {
      refusal.stringValue = String(localized: "Include Command, Control or Option.", locale: locale)
    }
    refresh()
  }

  private func stop() {
    guard let monitor else { return }
    NSEvent.removeMonitor(monitor)
    self.monitor = nil
    shortcut?.isRecording = false
  }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if newWindow == nil { stop() }
    super.viewWillMove(toWindow: newWindow)
  }
}

extension FloatingShortcutControls {
  func height(at width: CGFloat, place: Bool = false) -> CGFloat {
    func position(_ view: NSView, _ leading: CGFloat, _ offset: CGFloat, _ size: CGSize) {
      if place {
        view.frame = CGRect(
          origin: CGPoint(x: rtl ? width - leading - size.width : leading, y: offset), size: size)
      }
    }
    func text(_ field: NSTextField, x leading: CGFloat, y offset: CGFloat, width: CGFloat)
      -> CGFloat
    {
      let rect = CGRect(x: 0, y: 0, width: max(1, width), height: .greatestFiniteMagnitude)
      let height = ceil(field.cell?.cellSize(forBounds: rect).height ?? 0)
      position(field, leading, offset, CGSize(width: rect.width, height: height))
      return height
    }
    if place { dividers.removeAll(keepingCapacity: true) }
    let size = toggle.fittingSize
    let available = max(1, width - size.width - 12)
    let badgeSize = badge.intrinsicContentSize
    let inline = title.intrinsicContentSize.width + badgeSize.width + 16 <= available
    var top = text(title, x: 0, y: 0, width: inline ? title.intrinsicContentSize.width : available)
    let left = inline ? title.intrinsicContentSize.width + 11 : 5
    position(badge, left, inline ? floor((top - badgeSize.height) / 2) : top + 4, badgeSize)
    if !inline { top += badgeSize.height + 6 }
    top += 4
    top += text(detail, x: 0, y: top, width: available)
    position(toggle, width - size.width, floor((top - size.height) / 2), size)
    func separator() {
      if place { dividers.append(top + 10) }
      top += 20
    }
    if !recorder.isHidden {
      separator()
      let control = recorder.fittingSize
      let label = text(shortcutLabel, x: 0, y: top + 3, width: width - control.width - 8)
      position(recorder, width - control.width, top, control)
      top += max(label + 3, control.height)
      if !refusal.isHidden { top += 2 + text(refusal, x: 0, y: top + 2, width: width) }
    }
    if !problem.isHidden {
      separator()
      position(warning, 0, top, CGSize(width: 16, height: 16))
      top += max(16, text(problem, x: 22, y: top, width: width - 22))
    }
    if !suggestion.isHidden {
      separator()
      position(suggestion, 0, top, suggestion.fittingSize)
      top += suggestion.fittingSize.height
    }
    return top
  }

  override func layout() {
    super.layout()
    _ = height(at: bounds.width, place: true)
    needsDisplay = true
  }

  override func draw(_ dirtyRect: NSRect) {
    NSColor.tertiaryLabelColor.setStroke()
    let frame = badge.frame.insetBy(dx: -5, dy: -1)
    NSBezierPath(roundedRect: frame, xRadius: frame.height / 2, yRadius: frame.height / 2).stroke()
    NSColor.separatorColor.withAlphaComponent(0.12).setFill()
    for top in dividers { CGRect(x: 0, y: top, width: bounds.width, height: 1).fill() }
  }
}
