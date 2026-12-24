public import AppKit
import Carbon.HIToolbox
public import Foundation
public import Observation
import OmnigentPlatform

/// Non-activating floating New Agent panel shown over the frontmost app on the pointer's display.
public final class FloatingPanelController {
  /// Fixed panel width; height tracks content.
  public static let width: CGFloat = 680

  private var panel: FloatingPanelWindow?
  private var observers: [any NSObjectProtocol] = []
  private var escapeMonitor: Any?
  /// When true, Escape is handled by the panel's content instead of hiding the panel.
  public var contentClaimsEscape = false

  /// Creates a controller; the panel window is created lazily on first ``show(content:)``.
  public init() {}

  /// Whether the floating panel is currently visible.
  public var isVisible: Bool { panel?.isVisible == true }

  /// Shows the panel over the front app, building it on first use, and gives it keyboard focus.
  public func show(content: () -> NSView) {
    let panel = panel ?? makePanel(content: content())
    if !panel.isVisible {
      panel.setFrameOrigin(Self.origin(size: panel.frame.size, on: Self.pointerScreen()))
    }
    panel.orderFrontRegardless()
    panel.makeKey()
  }

  /// Replaces the panel's hosted content view if the panel has been created.
  public func replaceContent(_ content: NSView) {
    if let panel { Self.install(content, in: panel) }
  }

  /// Hides the panel while retaining its content for the next show.
  public func hide() { panel?.orderOut(nil) }

  private func makePanel(content: NSView) -> FloatingPanelWindow {
    let panel = FloatingPanelWindow(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 240))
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

  static func hidesFor(_ window: NSWindow, panel: NSWindow?) -> Bool {
    window !== panel && !(window is NSSavePanel) && window.sheetParent == nil
      && window.level == .normal
  }

  static func isBareEscape(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
    keyCode == 53 && modifiers.isDisjoint(with: [.shift, .command, .control, .option])
  }

  private static func pointerScreen() -> NSScreen? {
    let pointer = NSEvent.mouseLocation
    return NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) } ?? NSScreen.main
  }

  static func origin(size: CGSize, on screen: NSScreen?) -> CGPoint {
    guard let visible = screen?.visibleFrame else { return .zero }
    return origin(size: size, in: visible)
  }

  static func origin(size: CGSize, in visible: CGRect) -> CGPoint {
    CGPoint(
      x: (visible.midX - size.width / 2).rounded(),
      y: (visible.maxY - visible.height / 5 - size.height).rounded())
  }
}

final class FloatingPanelWindow: NSPanel {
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

  override func performClose(_ sender: Any?) { onHide?() }
  override func close() { onHide?() }
}

/// Registered system-wide shortcut released via ``unregister()``.
public protocol HotKeyRegistration: AnyObject {
  /// Releases the registered chord.
  func unregister()
}

extension SystemHotKey: HotKeyRegistration {}

/// Registers a global chord invoking `action` on each press.
public typealias HotKeyRegistrar =
  @MainActor (
    _ chord: HotKeyChord, _ action: @escaping @MainActor () -> Void
  ) throws(SystemHotKeyError) -> any HotKeyRegistration

/// Manages persistence, registration, and conflict suggestions for the floating panel shortcut.
@Observable
public final class FloatingPanelShortcut {
  /// Shortcut preference state (off or a specific chord).
  nonisolated public enum Setting: Hashable, Sendable {
    /// No system-wide shortcut.
    case off
    /// Chord that opens the panel.
    case chord(HotKeyChord)
  }

  static let defaultsKey = "desktop.floatingPanel.shortcut"
  static let offValue = "off"

  @ObservationIgnored private let defaults: UserDefaults
  @ObservationIgnored private let register: HotKeyRegistrar
  @ObservationIgnored private let reportIssue: DesktopIssueReporter
  @ObservationIgnored private var registration: (any HotKeyRegistration)?
  @ObservationIgnored private var registeredChord: HotKeyChord?

  /// Active shortcut setting; updating saves and re-registers.
  public var setting: Setting {
    didSet {
      save()
      apply()
    }
  }

  /// Whether a signed-in server enables the floating panel feature.
  public var isAvailable = false {
    didSet { if oldValue != isAvailable { apply() } }
  }

  /// Whether Settings is currently recording a replacement chord.
  public var isRecording = false {
    didSet { if oldValue != isRecording { apply() } }
  }

  /// Registration failure explanation, if the system refused the chord.
  public private(set) var problem: String?

  /// Unoccupied fallback chord suggested when the requested chord is in use.
  public private(set) var suggestion: HotKeyChord?

  /// Handler invoked when the active global shortcut fires.
  @ObservationIgnored public var onPress: @MainActor () -> Void = {}

  /// Currently registered chord, if any.
  public var activeChord: HotKeyChord? { registeredChord }

  /// Loads the saved shortcut preference and prepares registration.
  public init(
    defaults: UserDefaults = .standard, reportIssue: @escaping DesktopIssueReporter,
    register: HotKeyRegistrar? = nil
  ) {
    self.defaults = defaults
    self.reportIssue = reportIssue
    self.register = register ?? Self.systemRegistrar(reportIssue: reportIssue)
    let saved = Self.load(defaults)
    setting = saved.setting
    problem = saved.problem
  }

  private static func systemRegistrar(reportIssue: @escaping DesktopIssueReporter)
    -> HotKeyRegistrar
  {
    { chord, action throws(SystemHotKeyError) in
      try SystemHotKey(chord: chord, reportIssue: reportIssue, action: action)
    }
  }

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

final class FloatingShortcutControls: NativeLayoutView {
  private let title = NativeLabel("", font: .preferredFont(forTextStyle: .body))
  private let badge = NativeLabel("", font: .preferredFont(forTextStyle: .caption1), secondary: true, lines: 1)
  private let badgePill: NativeCardView
  private let detail = NativeLabel("", font: .preferredFont(forTextStyle: .callout), secondary: true)
  private let toggle = NativeToggle(id: "settings.floating-panel")
  private let shortcutLabel = NativeLabel("", font: .preferredFont(forTextStyle: .body))
  private let recorder = NativeButton("", id: "settings.floating-panel.shortcut")
  private let refusal = NativeLabel("", font: .preferredFont(forTextStyle: .caption1), secondary: true)
  private let warning = NativeIcon(symbol: "exclamationmark.triangle", pointSize: 16)
  private let problem = NativeLabel("", font: .preferredFont(forTextStyle: .callout), secondary: true)
  private let suggestion = NativeButton("", id: "settings.floating-panel.suggestion")
  private var shortcut: FloatingPanelShortcut?
  private var monitor: Any?
  private var locale = Locale.current
  private var rtl = false
  private var dividers: [CGFloat] = []

  override init(frame: CGRect) {
    badgePill = NativeCardView(
      cornerRadius: 8, borderWidth: 1, insets: ContentInsets(horizontal: 5, vertical: 1),
      content: badge)
    super.init(frame: frame)
    badgePill.fillColor = .clear
    badgePill.borderColor = .tertiaryLabel
    badge.identify("settings.floating-panel.system-wide")
    problem.identify("settings.floating-panel.problem")
    recorder.font = .monospacedDigit(size: NSFont.preferredFont(forTextStyle: .body).pointSize)
    toggle.onChange = { [weak self] isOn in
      guard let self else { return }
      self.shortcut?.setting = isOn ? .chord(.newAgentPanelDefault) : .off
      self.stop()
      self.refresh()
    }
    recorder.onPress = { [weak self] in self?.toggleRecording() }
    suggestion.onPress = { [weak self] in
      if let candidate = self?.shortcut?.suggestion { self?.shortcut?.setting = .chord(candidate) }
      self?.refresh()
    }
    for view in [
      title, badgePill, detail, toggle, shortcutLabel, recorder, refusal, warning, problem,
      suggestion,
    ] as [NativeView] {
      addSubview(view)
    }
    attachmentDidChange = { [weak self] attached in if !attached { self?.stop() } }
  }

  func apply(_ shortcut: FloatingPanelShortcut, in environment: NativeViewContext) {
    if self.shortcut !== shortcut { stop() }
    self.shortcut = shortcut
    locale = environment.locale
    rtl = environment.isRightToLeft
    title.value = String(localized: "Open New Agent from anywhere", locale: locale)
    badge.value = String(localized: "System-wide", locale: locale)
    detail.value = String(
      localized:
        "A system-wide shortcut: it opens the New Agent panel from any app, even when Omnigent is in the background.",
      locale: locale)
    shortcutLabel.value = String(localized: "Shortcut", locale: locale)
    toggle.configureAccessibility(label: title.value, help: detail.value)
    for control in [toggle, recorder, suggestion] as [NSControl] {
      control.isEnabled = environment.isEnabled
    }
    let align: NSTextAlignment = rtl ? .right : .left
    for field in [title, badge, detail, shortcutLabel, problem] { field.align(align) }
    refusal.align(rtl ? .left : .right)
    refresh()
  }

  private func refresh() {
    guard let shortcut else { return }
    let recording = shortcut.isRecording
    if case .chord(let chord) = shortcut.setting {
      toggle.isOn = true
      recorder.setTitle(
        recording ? String(localized: "Type a Shortcut…", locale: locale) : chord.displayText)
      recorder.setToolTip(
        recording
          ? String(localized: "Press Escape to cancel", locale: locale)
          : String(localized: "Click to record another shortcut", locale: locale))
      recorder.configureAccessibility(
        label: recording
          ? String(localized: "Recording a shortcut", locale: locale)
          : String(localized: "Shortcut \(chord.displayText)", locale: locale))
    } else {
      toggle.isOn = false
    }
    recorder.isHidden = !toggle.isOn
    if recorder.isHidden { stop() }
    shortcutLabel.isHidden = recorder.isHidden
    refusal.isHidden = monitor == nil || refusal.value.isEmpty
    problem.value = shortcut.problem ?? ""
    problem.isHidden = shortcut.problem == nil
    warning.isHidden = problem.isHidden
    if let candidate = shortcut.suggestion {
      suggestion.setTitle(String(localized: "Use \(candidate.displayText) instead", locale: locale))
    }
    suggestion.isHidden = problem.isHidden || shortcut.suggestion == nil
    invalidateMeasurement()
    unsafe superview?.needsLayout = true
  }

  private func toggleRecording() {
    guard let shortcut else { return }
    if monitor != nil {
      stop()
    } else if !shortcut.isRecording {
      refusal.value = ""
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
      refusal.value = String(localized: "Include Command, Control or Option.", locale: locale)
    }
    refresh()
  }

  private func stop() {
    guard let monitor else { return }
    NSEvent.removeMonitor(monitor)
    self.monitor = nil
    shortcut?.isRecording = false
  }

  func height(at width: CGFloat, place: Bool = false) -> CGFloat {
    func position(_ view: NSView, _ leading: CGFloat, _ offset: CGFloat, _ size: CGSize) {
      if place {
        view.place(
          x: rtl ? width - leading - size.width : leading, y: offset,
          width: size.width, height: size.height)
      }
    }
    func text(_ field: NativeLabel, x leading: CGFloat, y offset: CGFloat, width: CGFloat)
      -> CGFloat
    {
      let clamped = max(1, width)
      let height = field.height(for: clamped)
      position(field, leading, offset, CGSize(width: clamped, height: height))
      return height
    }
    if place { dividers.removeAll(keepingCapacity: true) }
    let size = toggle.fittingSize
    let available = max(1, width - size.width - 12)
    let badgeSize = badgePill.contentSizeThatFits()
    let titleWidth = title.lineWidth
    let inline = titleWidth + badgeSize.width + 6 <= available
    var top = text(title, x: 0, y: 0, width: inline ? titleWidth : available)
    let left = inline ? titleWidth + 6 : 0
    badgePill.cornerRadius = badgeSize.height / 2
    position(badgePill, left, inline ? floor((top - badgeSize.height) / 2) : top + 4, badgeSize)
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

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? 400
    return CGSize(width: width, height: height(at: width))
  }

  override func arrange(in rect: CGRect) {
    _ = height(at: rect.width, place: true)
    needsDisplay = true
  }

  override func draw(_ dirtyRect: NSRect) {
    NSColor.separatorColor.withAlphaComponent(0.12).setFill()
    for top in dividers { CGRect(x: 0, y: top, width: bounds.width, height: 1).fill() }
  }
}

/// Key code and modifiers representing a recorded system-wide shortcut chord.
nonisolated public struct HotKeyChord: Hashable, Sendable, Codable {
  /// Modifier keys held in a hot-key chord.
  nonisolated public struct Modifiers: OptionSet, Hashable, Sendable, Codable {
    /// Raw bitmask representation.
    public let rawValue: Int

    /// Creates modifiers from a raw bitmask.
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

  /// Virtual key code.
  public let keyCode: UInt16
  /// Modifier keys held with the key.
  public let modifiers: Modifiers
  /// Display label for the key (for example "Space" or "K").
  public let keyName: String

  /// Default shortcut chord (⇧⌘Space) for the floating New Agent panel.
  public static let newAgentPanelDefault = Self(
    keyCode: 49, modifiers: [.shift, .command], keyName: "Space")

  /// Creates a hot-key chord.
  public init(keyCode: UInt16, modifiers: Modifiers, keyName: String) {
    self.keyCode = keyCode
    self.modifiers = modifiers
    self.keyName = keyName
  }

  /// Parses a key event into a chord, requiring at least Command, Control, or Option.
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

  /// Menu-bar formatted chord string (for example "⇧⌘Space").
  public var displayText: String {
    let symbols: [(Modifiers, String)] = [
      (.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘"),
    ]
    return symbols.filter { modifiers.contains($0.0) }.map(\.1).joined() + keyName
  }

  private static let namedKeys: [UInt16: String] = [
    49: "Space", 36: "Return", 48: "Tab", 51: "Delete", 117: "Forward Delete", 53: "Esc",
    123: "←", 124: "→", 125: "↓", 126: "↑", 115: "Home", 119: "End", 116: "Page Up",
    121: "Page Down", 122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7",
    100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12",
  ]

  static func keyName(keyCode: UInt16, characters: String?) -> String? {
    if let name = namedKeys[keyCode] { return name }
    guard let characters, characters.count == 1,
      characters.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) })
    else { return nil }
    return characters.uppercased()
  }
}

/// Failure reason returned when registering or releasing a system-wide shortcut.
nonisolated public enum SystemHotKeyError: Error, Equatable, CustomStringConvertible {
  /// Chord is already registered by another app.
  case inUse(String)
  /// Carbon hot-key call failed with a non-zero OSStatus.
  case failed(String, Int32)

  /// User-facing description for Settings.
  public var description: String {
    switch self {
    case .inUse(let chord): "Another app already uses \(chord)."
    case .failed(let step, let status): "Couldn\u{2019}t \(step) (error \(status))."
    }
  }
}

/// Carbon-backed global hot key registration requiring no Accessibility permission.
@safe public final class SystemHotKey {
  private static let signature: OSType = 0x4F4D_4E49
  private static var actions: [UInt32: @MainActor () -> Void] = [:]
  private static var nextID: UInt32 = 1
  private static var handlerInstalled = false

  private let id: UInt32
  private let reference: EventHotKeyRef
  private let chord: HotKeyChord
  private let reportIssue: DesktopIssueReporter
  private var isRegistered = true

  /// Registers `chord` system-wide to invoke `action` on the main actor.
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

  /// Releases the global hot key registration.
  public func unregister() {
    guard isRegistered else { return }
    isRegistered = false
    Self.actions[id] = nil
    let status = unsafe UnregisterEventHotKey(reference)
    if status != noErr {
      reportIssue(.systemShortcut(.failed("release \(chord.displayText)", status)))
    }
  }

  static func fire(_ id: UInt32) { actions[id]?() }

  static func carbonModifiers(_ modifiers: HotKeyChord.Modifiers) -> UInt32 {
    var mask = 0
    if modifiers.contains(.command) { mask |= cmdKey }
    if modifiers.contains(.shift) { mask |= shiftKey }
    if modifiers.contains(.option) { mask |= optionKey }
    if modifiers.contains(.control) { mask |= controlKey }
    return UInt32(mask)
  }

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
