public import AppKit
import Carbon.HIToolbox
public import Foundation
public import Observation
import OmnigentPlatform

/// The floating New Agent panel: a small window over whatever app is in front, on the pointer's
/// display, that takes the keyboard without making Omnigent the active app (as Spotlight does).
/// Escape, its Close button and Command-W hide it, keeping what it holds; so does going to an
/// Omnigent window. Showing it again while it is up gives it the keyboard back. The app keeps
/// one for its lifetime, so its window observers are never removed.
public final class FloatingPanelController {
  /// The panel's width; its height follows its content.
  public static let width: CGFloat = 680

  private var panel: FloatingPanelWindow?
  private var observers: [any NSObjectProtocol] = []
  private var escapeMonitor: Any?
  /// The content answers Escape itself (the composer's completion list is open), so Escape
  /// closes that rather than hiding the panel.
  public var contentClaimsEscape = false

  /// Creates a controller; the panel is built on the first ``show(content:)``.
  public init() {}

  /// Whether the panel is on screen.
  public var isVisible: Bool { panel?.isVisible == true }

  /// Shows the panel over the front app, building it with `content` the first time, and gives
  /// it the keyboard. A panel already up only takes the keyboard back.
  /// - Parameter content: The panel's content, kept between shows.
  public func show(content: () -> NSView) {
    let panel = panel ?? makePanel(content: content())
    if !panel.isVisible {
      panel.setFrameOrigin(Self.origin(size: panel.frame.size, on: Self.pointerScreen()))
    }
    panel.orderFrontRegardless()
    panel.makeKey()
  }

  /// Replaces what the panel shows, as after a launch that clears it.
  /// - Parameter content: The new content.
  public func replaceContent(_ content: NSView) {
    if let panel { Self.install(content, in: panel) }
  }

  /// Hides the panel, keeping its content for the next show.
  public func hide() {
    panel?.orderOut(nil)
  }

  private func makePanel(content: NSView) -> FloatingPanelWindow {
    let panel = FloatingPanelWindow(
      contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 240))
    Self.install(content, in: panel)
    panel.onHide = { [weak self] in self?.hide() }
    self.panel = panel
    observe(panel)
    return panel
  }

  private static func install(_ content: NSView, in panel: FloatingPanelWindow) {
    let controller = NSViewController()
    controller.view = content
    panel.contentViewController = controller
    let resize = { [weak panel, weak content] in
      guard let panel, let content, panel.contentViewController?.view === content else { return }
      let measured = content.contentSizeThatFits(width: width).height
      let height = measured > 0 ? measured : content.fittingSize.height
      guard height > 0, height != panel.frame.height else { return }
      let frame = panel.frame
      panel.setFrame(
        CGRect(x: frame.minX, y: frame.maxY - height, width: width, height: height),
        display: panel.isVisible)
    }
    (content as? NativeLayoutView)?.sizeDidChange = resize
    resize()
  }

  /// Hides the panel when one of Omnigent's own windows takes the keyboard (not an open or save
  /// panel the composer showed), and when Escape is pressed in it.
  private func observe(_ panel: FloatingPanelWindow) {
    observers.append(
      NotificationCenter.default.addObserver(
        forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main
      ) { [weak self] notification in
        let window = notification.object as? NSWindow
        MainActor.assumeIsolated {
          guard let self, let window, Self.hidesFor(window, panel: self.panel) else { return }
          self.hide()
        }
      })
    escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard let self, let panel = self.panel, event.window === panel, !self.contentClaimsEscape,
        Self.isBareEscape(keyCode: event.keyCode, modifiers: event.modifierFlags)
      else { return event }
      self.hide()
      return nil
    }
  }

  /// Whether `window` taking the keyboard hides the panel.
  static func hidesFor(_ window: NSWindow, panel: NSWindow?) -> Bool {
    window !== panel && !(window is NSSavePanel) && window.sheetParent == nil
      && window.level == .normal
  }

  /// Escape with no modifier.
  static func isBareEscape(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
    keyCode == 53 && modifiers.isDisjoint(with: [.shift, .command, .control, .option])
  }

  /// The screen under the pointer, else the main one.
  private static func pointerScreen() -> NSScreen? {
    let pointer = NSEvent.mouseLocation
    return NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) } ?? NSScreen.main
  }

  /// Where a panel of `size` sits on `screen`: centred, a fifth of the way down, as Spotlight.
  /// - Parameters:
  ///   - size: The panel's size.
  ///   - screen: The screen, or `nil` for the origin.
  /// - Returns: The panel's bottom-left corner.
  static func origin(size: CGSize, on screen: NSScreen?) -> CGPoint {
    guard let visible = screen?.visibleFrame else { return .zero }
    return origin(size: size, in: visible)
  }

  /// Where a panel of `size` sits in `visible`, a screen's usable area.
  static func origin(size: CGSize, in visible: CGRect) -> CGPoint {
    CGPoint(
      x: (visible.midX - size.width / 2).rounded(),
      y: (visible.maxY - visible.height / 5 - size.height).rounded())
  }

}

/// The panel's window: non-activating, above other apps' windows, on every Space and over
/// full-screen apps, with a transparent title bar that only holds the Close button.
final class FloatingPanelWindow: NSPanel {
  /// Hides the panel instead of closing it.
  var onHide: (@MainActor () -> Void)?

  init(contentRect: NSRect) {
    super.init(
      contentRect: contentRect,
      styleMask: [.titled, .closable, .fullSizeContentView, .nonactivatingPanel],
      backing: .buffered, defer: true)
    isFloatingPanel = true
    level = .floating
    hidesOnDeactivate = false
    becomesKeyOnlyIfNeeded = false
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    titleVisibility = .hidden
    titlebarAppearsTransparent = true
    isMovableByWindowBackground = true
    isReleasedWhenClosed = false
    standardWindowButton(.miniaturizeButton)?.isHidden = true
    standardWindowButton(.zoomButton)?.isHidden = true
    title = "New Agent"
    setAccessibilityIdentifier("floating-new-agent-panel")
  }

  override var canBecomeKey: Bool { true }

  // The Close button and Command-W hide the panel, keeping the draft.
  override func performClose(_ sender: Any?) { onHide?() }
  override func close() { onHide?() }
}

/// A registered system-wide shortcut, released with ``unregister()``.
public protocol HotKeyRegistration: AnyObject {
  /// Releases the chord.
  func unregister()
}

extension SystemHotKey: HotKeyRegistration {}

/// Registers a chord system-wide, calling the action on each press.
public typealias HotKeyRegistrar =
  @MainActor (
    _ chord: HotKeyChord, _ action: @escaping @MainActor () -> Void
  ) throws(SystemHotKeyError) -> any HotKeyRegistration

/// The floating New Agent panel's system-wide shortcut, as the desktop app's Settings row
/// "Open New Agent from anywhere" sets it: off, or a chord (⇧⌘Space by default). The chord is
/// registered only while a signed-in server turns the panel on (`floating_composer`), and is
/// released while Settings records a new one, so pressing the old chord records it.
@Observable
public final class FloatingPanelShortcut {
  /// The row's setting.
  nonisolated public enum Setting: Hashable, Sendable {
    /// No system-wide shortcut.
    case off
    /// This chord opens the panel.
    case chord(HotKeyChord)
  }

  static let defaultsKey = "desktop.floatingPanel.shortcut"
  static let offValue = "off"

  @ObservationIgnored private let defaults: UserDefaults
  @ObservationIgnored private let register: HotKeyRegistrar
  @ObservationIgnored private let reportIssue: DesktopIssueReporter
  @ObservationIgnored private var registration: (any HotKeyRegistration)?
  @ObservationIgnored private var registeredChord: HotKeyChord?

  /// Off, or the chord. Setting it saves it and registers the new chord.
  public var setting: Setting {
    didSet {
      save()
      apply()
    }
  }

  /// A signed-in server turns the panel on. Settings shows the row only then.
  public var isAvailable = false {
    didSet { if oldValue != isAvailable { apply() } }
  }

  /// Settings is recording a chord: the current one is released meanwhile.
  public var isRecording = false {
    didSet { if oldValue != isRecording { apply() } }
  }

  /// Why the chord isn't registered, when the system refused it.
  public private(set) var problem: String?

  /// A replacement the system accepted when the requested chord was taken.
  public private(set) var suggestion: HotKeyChord?

  /// What pressing the chord does: shows the panel.
  @ObservationIgnored public var onPress: @MainActor () -> Void = {}

  /// The chord registered right now, if any.
  public var activeChord: HotKeyChord? { registeredChord }

  /// Reads the saved setting.
  /// - Parameters:
  ///   - defaults: The store.
  ///   - reportIssue: Where a refused or released chord's failure is reported too.
  ///   - register: Registers a chord; the system's hot keys when `nil` (tests pass a fake).
  public init(
    defaults: UserDefaults = .standard, reportIssue: @escaping DesktopIssueReporter,
    register: HotKeyRegistrar? = nil
  ) {
    self.defaults = defaults
    self.reportIssue = reportIssue
    if let register {
      self.register = register
    } else {
      self.register = Self.systemRegistrar(reportIssue: reportIssue)
    }
    let saved = Self.load(defaults)
    setting = saved.setting
    problem = saved.problem
  }

  /// Registers chords with the system's hot keys.
  private static func systemRegistrar(reportIssue: @escaping DesktopIssueReporter)
    -> HotKeyRegistrar
  {
    { chord, action throws(SystemHotKeyError) in
      try SystemHotKey(chord: chord, reportIssue: reportIssue, action: action)
    }
  }

  /// The saved setting: off, a chord, or ⇧⌘Space when nothing was saved. A saved chord that
  /// can't be read keeps the default and says why.
  static func load(_ defaults: UserDefaults) -> (setting: Setting, problem: String?) {
    if defaults.string(forKey: defaultsKey) == offValue { return (.off, nil) }
    guard let data = defaults.data(forKey: defaultsKey) else {
      return (.chord(.newAgentPanelDefault), nil)
    }
    do {
      return (.chord(try JSONDecoder().decode(HotKeyChord.self, from: data)), nil)
    } catch {
      return (
        .chord(.newAgentPanelDefault),
        "The saved shortcut couldn\u{2019}t be read (\(error.localizedDescription)); "
          + "using \(HotKeyChord.newAgentPanelDefault.displayText)."
      )
    }
  }

  private func save() {
    switch setting {
    case .off:
      defaults.set(Self.offValue, forKey: Self.defaultsKey)
    case .chord(let chord):
      do {
        defaults.set(try JSONEncoder().encode(chord), forKey: Self.defaultsKey)
      } catch {
        problem = "Couldn\u{2019}t save \(chord.displayText): \(error.localizedDescription)"
      }
    }
  }

  /// Registers the chord that should be live, releasing any other.
  private func apply() {
    var wanted: HotKeyChord?
    if isAvailable, !isRecording, case .chord(let chord) = setting { wanted = chord }
    guard wanted != registeredChord || (wanted == nil && problem != nil) else { return }
    registration?.unregister()
    registration = nil
    registeredChord = nil
    suggestion = nil
    problem = nil
    guard let wanted else { return }
    do {
      registration = try register(wanted) { [weak self] in self?.onPress() }
      registeredChord = wanted
    } catch {
      problem = error.description
      if case .inUse = error { suggestion = firstFreeAlternative(to: wanted) }
      reportIssue(.systemShortcut(error))
    }
  }
  private func firstFreeAlternative(to taken: HotKeyChord) -> HotKeyChord? {
    let alternatives = [
      HotKeyChord(keyCode: 49, modifiers: [.control, .option, .shift], keyName: "Space"),
      HotKeyChord(keyCode: 40, modifiers: [.control, .option, .shift], keyName: "K"),
    ]
    for chord in alternatives
    where chord.keyCode != taken.keyCode || chord.modifiers != taken.modifiers {
      do {
        let probe = try register(chord) {}
        probe.unregister()
        return chord
      } catch {
        if case .failed = error { reportIssue(.systemShortcut(error)) }
      }
    }
    return nil
  }

}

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

/// A key and the modifiers held with it, as a system-wide shortcut records it.
nonisolated public struct HotKeyChord: Hashable, Sendable, Codable {
  /// The modifiers, in the menu bar's order.
  nonisolated public struct Modifiers: OptionSet, Hashable, Sendable, Codable {
    /// The bits.
    public let rawValue: Int

    /// Creates modifiers from their bits.
    /// - Parameter rawValue: The bits.
    public init(rawValue: Int) { self.rawValue = rawValue }

    /// Control (⌃).
    public static let control = Self(rawValue: 1 << 0)
    /// Option (⌥).
    public static let option = Self(rawValue: 1 << 1)
    /// Shift (⇧).
    public static let shift = Self(rawValue: 1 << 2)
    /// Command (⌘).
    public static let command = Self(rawValue: 1 << 3)
  }

  /// The virtual key code.
  public let keyCode: UInt16
  /// The modifiers held.
  public let modifiers: Modifiers
  /// The key's name as Settings shows it ("Space", "K").
  public let keyName: String

  /// Space with Shift and Command, the New Agent panel's default, as on the desktop app.
  public static let newAgentPanelDefault = Self(
    keyCode: 49, modifiers: [.shift, .command], keyName: "Space")

  /// Creates a chord.
  /// - Parameters:
  ///   - keyCode: The virtual key code.
  ///   - modifiers: The modifiers.
  ///   - keyName: The key's name.
  public init(keyCode: UInt16, modifiers: Modifiers, keyName: String) {
    self.keyCode = keyCode
    self.modifiers = modifiers
    self.keyName = keyName
  }

  /// The chord a key press records, or `nil` when it holds none of Command, Control and
  /// Option: a system-wide shortcut without one would take ordinary typing from every app.
  /// - Parameters:
  ///   - keyCode: The key's virtual key code.
  ///   - flags: The modifiers held.
  ///   - characters: The key's characters without modifiers.
  public init?(keyCode: UInt16, flags: NSEvent.ModifierFlags, characters: String?) {
    var modifiers: Modifiers = []
    if flags.contains(.control) { modifiers.insert(.control) }
    if flags.contains(.option) { modifiers.insert(.option) }
    if flags.contains(.shift) { modifiers.insert(.shift) }
    if flags.contains(.command) { modifiers.insert(.command) }
    guard !modifiers.isDisjoint(with: [.command, .control, .option]),
      let name = Self.keyName(keyCode: keyCode, characters: characters)
    else { return nil }
    self.init(keyCode: keyCode, modifiers: modifiers, keyName: name)
  }

  /// The chord as the menu bar writes one: "⇧⌘Space".
  public var displayText: String {
    let symbols: [(Modifiers, String)] = [
      (.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘"),
    ]
    return symbols.filter { modifiers.contains($0.0) }.map(\.1).joined() + keyName
  }

  /// Keys whose characters don't name them.
  private static let namedKeys: [UInt16: String] = [
    49: "Space", 36: "Return", 48: "Tab", 51: "Delete", 117: "Forward Delete", 53: "Esc",
    123: "←", 124: "→", 125: "↓", 126: "↑", 115: "Home", 119: "End", 116: "Page Up",
    121: "Page Down", 122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7",
    100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12",
  ]

  /// A key's name: its own for keys like Space, else its character upper-cased.
  static func keyName(keyCode: UInt16, characters: String?) -> String? {
    if let name = namedKeys[keyCode] { return name }
    guard let characters, characters.count == 1,
      characters.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) })
    else { return nil }
    return characters.uppercased()
  }
}

/// Why a system-wide shortcut could not be registered.
nonisolated public enum SystemHotKeyError: Error, Equatable, CustomStringConvertible {
  /// Another app already registered the chord.
  case inUse(String)
  /// The system refused for another reason, with its status code.
  case failed(String, Int32)

  /// What went wrong, for Settings.
  public var description: String {
    switch self {
    case .inUse(let chord): "Another app already uses \(chord)."
    case .failed(let step, let status): "Couldn\u{2019}t \(step) (error \(status))."
    }
  }
}

/// One system-wide shortcut, registered with the Carbon hot-key API. It needs no Accessibility
/// permission: the system hands this app only this chord, and only while it is registered.
/// Safe to use: the Carbon reference it keeps is released exactly once and never handed out.
@safe public final class SystemHotKey {
  /// Four characters that mark this app's hot keys ("OMNI").
  private static let signature: OSType = 0x4F4D_4E49
  private static var actions: [UInt32: @MainActor () -> Void] = [:]
  private static var nextID: UInt32 = 1
  private static var handlerInstalled = false

  private let id: UInt32
  private let reference: EventHotKeyRef
  private let chord: HotKeyChord
  private let reportIssue: DesktopIssueReporter
  private var isRegistered = true

  /// Registers `chord`, system-wide, to run `action` on the main actor.
  /// - Parameters:
  ///   - chord: The keys.
  ///   - reportIssue: Where a failure to release the chord goes.
  ///   - action: What pressing them does.
  /// - Throws: `.inUse` when another app holds the chord, `.failed` for any other refusal.
  public init(
    chord: HotKeyChord, reportIssue: @escaping DesktopIssueReporter,
    action: @escaping @MainActor () -> Void
  ) throws(SystemHotKeyError) {
    try Self.installHandler()
    let id = Self.nextID
    Self.nextID += 1
    var reference: EventHotKeyRef?
    let status = unsafe RegisterEventHotKey(
      UInt32(chord.keyCode), Self.carbonModifiers(chord.modifiers),
      EventHotKeyID(signature: Self.signature, id: id), GetApplicationEventTarget(), 0,
      &reference)
    guard status == noErr, let reference = unsafe reference else {
      if status == OSStatus(eventHotKeyExistsErr) { throw .inUse(chord.displayText) }
      throw .failed("register \(chord.displayText)", status)
    }
    self.id = id
    self.chord = chord
    self.reportIssue = reportIssue
    unsafe self.reference = reference
    Self.actions[id] = action
  }

  /// Releases the chord; pressing it reaches other apps again. Owners call it before letting go.
  public func unregister() {
    guard isRegistered else { return }
    isRegistered = false
    Self.actions[id] = nil
    let status = unsafe UnregisterEventHotKey(reference)
    if status != noErr {
      reportIssue(.systemShortcut(.failed("release \(chord.displayText)", status)))
    }
  }

  /// Runs the action registered under `id`.
  static func fire(_ id: UInt32) {
    actions[id]?()
  }

  /// Carbon's modifier mask for `modifiers`.
  static func carbonModifiers(_ modifiers: HotKeyChord.Modifiers) -> UInt32 {
    var mask = 0
    if modifiers.contains(.command) { mask |= cmdKey }
    if modifiers.contains(.shift) { mask |= shiftKey }
    if modifiers.contains(.option) { mask |= optionKey }
    if modifiers.contains(.control) { mask |= controlKey }
    return UInt32(mask)
  }

  /// Listens for hot-key presses on the application's event target, once.
  private static func installHandler() throws(SystemHotKeyError) {
    guard !handlerInstalled else { return }
    var eventType = EventTypeSpec(
      eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    let status = unsafe InstallEventHandler(
      GetApplicationEventTarget(), handleHotKey, 1, &eventType, nil, nil)
    guard status == noErr else { throw .failed("listen for system-wide shortcuts", status) }
    handlerInstalled = true
  }
}

/// Carbon's callback for a pressed hot key, on the main thread's event loop.
private nonisolated func handleHotKey(
  _ call: EventHandlerCallRef?, _ event: EventRef?, _ userData: UnsafeMutableRawPointer?
) -> OSStatus {
  guard let event = unsafe event else { return OSStatus(eventNotHandledErr) }
  var hotKeyID = EventHotKeyID()
  let status = unsafe GetEventParameter(
    event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
    MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
  guard status == noErr, hotKeyID.signature == 0x4F4D_4E49 else { return status }
  let id = hotKeyID.id
  MainActor.assumeIsolated { SystemHotKey.fire(id) }
  return noErr
}
