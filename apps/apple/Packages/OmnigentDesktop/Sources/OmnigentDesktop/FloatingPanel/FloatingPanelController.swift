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
      let screen =
        NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }
        ?? NSScreen.main
      panel.setFrameOrigin(Self.origin(size: panel.frame.size, on: screen))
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
    (panel.onHide, self.panel) = ({ [weak self] in self?.hide() }, panel)
    observers.append(
      NotificationCenter.default.addObserver(
        forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main
      ) { [weak self] note in
        let win = note.object as? NSWindow
        MainActor.assumeIsolated {
          if let self, let win, Self.hidesFor(win, panel: self.panel) { self.hide() }
        }
      })
    escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard let self, let panel = self.panel, event.window === panel, !self.contentClaimsEscape,
        Self.isBareEscape(keyCode: event.keyCode, modifiers: event.modifierFlags)
      else { return event }
      self.hide()
      return nil
    }
    return panel
  }
  private static func install(_ content: NSView, in panel: FloatingPanelWindow) {
    let ctl = NSViewController()
    (ctl.view, panel.contentViewController) = (content, ctl)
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
  static func hidesFor(_ window: NSWindow, panel: NSWindow?) -> Bool {
    window !== panel && !(window is NSSavePanel) && window.sheetParent == nil
      && window.level == .normal
  }
  static func isBareEscape(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
    keyCode == 53 && modifiers.isDisjoint(with: [.shift, .command, .control, .option])
  }
  static func origin(size: CGSize, on screen: NSScreen?) -> CGPoint {
    screen.map { origin(size: size, in: $0.visibleFrame) } ?? .zero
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
    (isFloatingPanel, level, hidesOnDeactivate, becomesKeyOnlyIfNeeded) =
      (true, .floating, false, false)
    (collectionBehavior, titleVisibility, titlebarAppearsTransparent) =
      ([.canJoinAllSpaces, .fullScreenAuxiliary], .hidden, true)
    (isMovableByWindowBackground, isReleasedWhenClosed, title) = (true, false, "New Agent")
    standardWindowButton(.miniaturizeButton)?.isHidden = true
    standardWindowButton(.zoomButton)?.isHidden = true
    setAccessibilityIdentifier("floating-new-agent-panel")
  }
  override var canBecomeKey: Bool { true }
  override func performClose(_ sender: Any?) { onHide?() }
  override func close() { onHide?() }
}

/// Registered system-wide shortcut released via ``unregister()``.
public protocol HotKeyRegistration: AnyObject { func unregister() }

extension SystemHotKey: HotKeyRegistration {}

/// Registers a global chord invoking `action` on each press.
public typealias HotKeyRegistrar =
  @MainActor (
    _ chord: HotKeyChord, _ action: @escaping @MainActor () -> Void
  ) throws(SystemHotKeyError) -> any HotKeyRegistration

/// Manages persistence, registration, and conflict suggestions for the floating panel shortcut.
@Observable public final class FloatingPanelShortcut {
  /// Shortcut preference state (off or a specific chord).
  nonisolated public enum Setting: Hashable, Sendable {
    case off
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
  public var isAvailable = false { didSet { if oldValue != isAvailable { apply() } } }
  /// Whether Settings is currently recording a replacement chord.
  public var isRecording = false { didSet { if oldValue != isRecording { apply() } } }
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
    (self.defaults, self.reportIssue) = (defaults, reportIssue)
    if let register {
      self.register = register
    } else {
      self.register = { chord, action throws(SystemHotKeyError) in
        try SystemHotKey(chord: chord, reportIssue: reportIssue, action: action)
      }
    }
    (setting, problem) = Self.load(defaults)
  }
  static func load(_ defaults: UserDefaults) -> (setting: Setting, problem: String?) {
    if defaults.string(forKey: defaultsKey) == offValue { return (.off, nil) }
    guard let data = defaults.data(forKey: defaultsKey) else {
      return (.chord(.newAgentPanelDefault), nil)
    }
    do { return (.chord(try JSONDecoder().decode(HotKeyChord.self, from: data)), nil) } catch {
      return (
        .chord(.newAgentPanelDefault),
        "The saved shortcut couldn\u{2019}t be read (\(error.localizedDescription)); "
          + "using \(HotKeyChord.newAgentPanelDefault.displayText)."
      )
    }
  }
  private func save() {
    switch setting {
    case .off: defaults.set(Self.offValue, forKey: Self.defaultsKey)
    case .chord(let chord):
      do { defaults.set(try JSONEncoder().encode(chord), forKey: Self.defaultsKey) } catch {
        problem = "Couldn\u{2019}t save \(chord.displayText): \(error.localizedDescription)"
      }
    }
  }
  private func apply() {
    var wanted: HotKeyChord?
    if isAvailable, !isRecording, case .chord(let chord) = setting { wanted = chord }
    guard wanted != registeredChord || (wanted == nil && problem != nil) else { return }
    registration?.unregister()
    (registration, registeredChord, suggestion, problem) = (nil, nil, nil, nil)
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
    let alts = [
      HotKeyChord(keyCode: 49, modifiers: [.control, .option, .shift], keyName: "Space"),
      HotKeyChord(keyCode: 40, modifiers: [.control, .option, .shift], keyName: "K"),
    ]
    for chord in alts where chord.keyCode != taken.keyCode || chord.modifiers != taken.modifiers {
      do {
        try register(chord) {}.unregister()
        return chord
      } catch { if case .failed = error { reportIssue(.systemShortcut(error)) } }
    }
    return nil
  }
}

final class FloatingShortcutControls: StackRow {
  static func content(_ shortcut: FloatingPanelShortcut) -> NativeSettingsContent {
    .row(
      reuseID: "settings.floating-panel", make: { FloatingShortcutControls() },
      update: { $0.apply(shortcut, in: $1) })
  }
  private let title = NativeLabel.styled()
  private let badge = NativeLabel.styled("", .caption1, secondary: true, lines: 1)
  private let detail = NativeLabel.styled("", .callout, secondary: true)
  private let toggle = NativeToggle(id: "settings.floating-panel")
  private let shortcutLabel = NativeLabel.styled()
  private let recorder = NativeButton("", id: "settings.floating-panel.shortcut")
  private let refusal = NativeLabel.styled("", .caption1, secondary: true)
  private let problem = NativeLabel.styled("", .callout, secondary: true)
  private let suggestion = NativeButton("", id: "settings.floating-panel.suggestion")
  private var directedViews: [NativeView] = []
  private var shortcutSection: NativeStack?
  private var problemSection: NativeStack?
  private var suggestionSection: NativeStack?
  private var shortcut: FloatingPanelShortcut?
  private var monitor: Any?
  private var locale = Locale.current
  init() {
    let pill = NativeCardView(
      cornerRadius: 8, borderWidth: 1, insets: ContentInsets(horizontal: 5, vertical: 1),
      content: badge)
    (pill.fillColor, pill.borderColor) = (.clear, .tertiaryLabel)
    let titleBadge = NativeWrapRow(spacing: 6, views: [title, pill])
    super.init(.vertical, spacing: 10)
    badge.identify("settings.floating-panel.system-wide")
    problem.identify("settings.floating-panel.problem")
    recorder.font = .monospacedDigit(size: NSFont.preferredFont(forTextStyle: .body).pointSize)
    toggle.onChange = { [weak self] isOn in
      guard let self else { return }
      shortcut?.setting = isOn ? .chord(.newAgentPanelDefault) : .off
      stop()
      refresh()
    }
    recorder.onPress = { [weak self] in self?.toggleRecording() }
    suggestion.onPress = { [weak self] in
      if let cand = self?.shortcut?.suggestion { self?.shortcut?.setting = .chord(cand) }
      self?.refresh()
    }
    func section(_ content: NativeView) -> NativeStack {
      let divider = NativeRule()
      divider.setOpacity(0.12)
      let sec = NativeStack(.vertical, spacing: 10, views: [divider, content])
      root.append(sec)
      return sec
    }
    let headerRow = NativeStack(.horizontal, spacing: 12, alignment: .center)
    headerRow.append(NativeStack(.vertical, spacing: 4, views: [titleBadge, detail]), share: 1)
    headerRow.append(toggle)
    root.append(headerRow)
    let shortcutLine = NativeStack(.horizontal, spacing: 8, alignment: .center)
    shortcutLine.append(shortcutLabel, share: 1)
    shortcutLine.append(recorder)
    shortcutSection = section(NativeStack(.vertical, spacing: 2, views: [shortcutLine, refusal]))
    let problemRow = NativeStack(.horizontal, spacing: 6, alignment: .start)
    problemRow.append(NativeIcon(symbol: "exclamationmark.triangle", pointSize: 16), fixed: 16)
    problemRow.append(problem, share: 1)
    problemSection = section(problemRow)
    let suggestionRow = NativeStack(.horizontal, alignment: .center, views: [suggestion])
    suggestionRow.appendSpace()
    suggestionSection = section(suggestionRow)
    directedViews = [root, headerRow, titleBadge, shortcutLine, problemRow, suggestionRow]
    attachmentDidChange = { [weak self] in if !$0 { self?.stop() } }
  }
  func apply(_ shortcut: FloatingPanelShortcut, in env: NativeViewContext) {
    if self.shortcut !== shortcut { stop() }
    (self.shortcut, locale) = (shortcut, env.locale)
    let rtl = env.isRightToLeft
    for view in directedViews { view.applyRTL(rtl) }
    title.value = loc("Open New Agent from anywhere", locale)
    badge.value = loc("System-wide", locale)
    detail.value = loc(
      "A system-wide shortcut: it opens the New Agent panel from any app, even when Omnigent is in the background.",
      locale)
    shortcutLabel.value = loc("Shortcut", locale)
    toggle.configureAccessibility(label: title.value, help: detail.value)
    for ctl in [toggle, recorder, suggestion] as [NSControl] { ctl.isEnabled = env.isEnabled }
    for field in [title, badge, detail, shortcutLabel, problem] {
      field.align(rtl ? .right : .left)
    }
    refusal.align(rtl ? .left : .right)
    refresh()
  }
  private func refresh() {
    guard let shortcut else { return }
    let rec = shortcut.isRecording
    if case .chord(let chord) = shortcut.setting {
      toggle.isOn = true
      recorder.setTitle(rec ? loc("Type a Shortcut…", locale) : chord.displayText)
      recorder.setToolTip(
        rec
          ? loc("Press Escape to cancel", locale) : loc("Click to record another shortcut", locale))
      recorder.configureAccessibility(
        label: rec
          ? loc("Recording a shortcut", locale) : loc("Shortcut \(chord.displayText)", locale))
    } else {
      toggle.isOn = false
      stop()
    }
    shortcutSection?.isHidden = !toggle.isOn
    refusal.isHidden = monitor == nil || refusal.value.isEmpty
    problem.value = shortcut.problem ?? ""
    let hideProb = shortcut.problem == nil
    problemSection?.isHidden = hideProb
    if let cand = shortcut.suggestion {
      suggestion.setTitle(loc("Use \(cand.displayText) instead", locale))
    }
    suggestionSection?.isHidden = hideProb || shortcut.suggestion == nil
    invalidateMeasurement()
    parentView?.needsLayout = true
  }
  private func toggleRecording() {
    guard let shortcut else { return }
    if monitor != nil {
      stop()
    } else if !shortcut.isRecording {
      (refusal.value, shortcut.isRecording) = ("", true)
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
      refusal.value = loc("Include Command, Control or Option.", locale)
    }
    refresh()
  }
  private func stop() {
    guard let monitor else { return }
    NSEvent.removeMonitor(monitor)
    self.monitor = nil
    shortcut?.isRecording = false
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
    (self.keyCode, self.modifiers, self.keyName) = (keyCode, modifiers, keyName)
  }
  /// Parses a key event into a chord, requiring at least Command, Control, or Option.
  public init?(keyCode: UInt16, flags: NSEvent.ModifierFlags, characters: String?) {
    let mapping: [(NSEvent.ModifierFlags, Modifiers)] = [
      (.control, .control), (.option, .option), (.shift, .shift), (.command, .command),
    ]
    let mods = mapping.reduce(into: Modifiers()) { if flags.contains($1.0) { $0.insert($1.1) } }
    guard !mods.isDisjoint(with: [.command, .control, .option]),
      let name = Self.keyName(keyCode: keyCode, characters: characters)
    else { return nil }
    self.init(keyCode: keyCode, modifiers: mods, keyName: name)
  }
  /// Menu-bar formatted chord string (for example "⇧⌘Space").
  public var displayText: String {
    let syms: [(Modifiers, String)] = [
      (.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘"),
    ]
    return syms.filter { modifiers.contains($0.0) }.map(\.1).joined() + keyName
  }
  private static let namedKeys: [UInt16: String] = [
    49: "Space", 36: "Return", 48: "Tab", 51: "Delete", 117: "Forward Delete", 53: "Esc",
    123: "←", 124: "→", 125: "↓", 126: "↑", 115: "Home", 119: "End", 116: "Page Up",
    121: "Page Down", 122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7",
    100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12",
  ]
  static func keyName(keyCode: UInt16, characters: String?) -> String? {
    if let name = namedKeys[keyCode] { return name }
    guard let chars = characters, chars.count == 1,
      chars.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) })
    else { return nil }
    return chars.uppercased()
  }
}

/// Failure reason returned when registering or releasing a system-wide shortcut.
nonisolated public enum SystemHotKeyError: Error, Equatable, CustomStringConvertible {
  case inUse(String)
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
    var ref: EventHotKeyRef?
    let status = unsafe RegisterEventHotKey(
      UInt32(chord.keyCode), Self.carbonModifiers(chord.modifiers),
      EventHotKeyID(signature: Self.signature, id: id), GetApplicationEventTarget(), 0, &ref)
    guard status == noErr, let ref = unsafe ref else {
      if status == OSStatus(eventHotKeyExistsErr) { throw .inUse(chord.displayText) }
      throw .failed("register \(chord.displayText)", status)
    }
    (self.id, self.chord, self.reportIssue) = (id, chord, reportIssue)
    unsafe reference = ref
    Self.actions[id] = action
  }
  /// Releases the global hot key registration.
  public func unregister() {
    guard isRegistered else { return }
    (isRegistered, Self.actions[id]) = (false, nil)
    let status = unsafe UnregisterEventHotKey(reference)
    if status != noErr {
      reportIssue(.systemShortcut(.failed("release \(chord.displayText)", status)))
    }
  }
  static func fire(_ id: UInt32) { actions[id]?() }
  static func carbonModifiers(_ modifiers: HotKeyChord.Modifiers) -> UInt32 {
    let map: [(HotKeyChord.Modifiers, Int)] = [
      (.command, cmdKey), (.shift, shiftKey), (.option, optionKey), (.control, controlKey),
    ]
    return UInt32(map.reduce(0) { modifiers.contains($1.0) ? $0 | $1.1 : $0 })
  }
  private static func installHandler() throws(SystemHotKeyError) {
    guard !handlerInstalled else { return }
    var spec = EventTypeSpec(
      eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    let status = unsafe InstallEventHandler(
      GetApplicationEventTarget(), handleHotKey, 1, &spec, nil, nil)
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
