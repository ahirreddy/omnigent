// The AppKit view a libghostty surface renders into, with keyboard (including IME), mouse,
// scroll and edit-menu handling.
//
// Adapted from Ghostty's macOS app (`macos/Sources/Ghostty/Surface View/SurfaceView_AppKit.swift`
// and `NSEvent+Extension.swift`), MIT License, Copyright (c) 2024 Mitchell Hashimoto, Ghostty
// contributors. See THIRD_PARTY_NOTICES.md.

#if os(macOS)
  import AppKit
  import OmnigentGhosttyKit

  /// The view a terminal surface renders into. libghostty makes it layer-hosting and attaches its
  /// Metal (IOSurface) layer; this class feeds it input and size.
  final class TerminalSurfaceNSView: NSView, NSMenuItemValidation {
    weak var controller: TerminalSurfaceController?

    /// Whether a `keyDown` is running `interpretKeyEvents`.
    var interpretingKeyDown = false
    /// Text `interpretKeyEvents` committed during the current `keyDown`.
    var keyText: [String] = []
    var markedText = NSMutableAttributedString()
    var trackingArea: NSTrackingArea?
    var focused = false
    /// Follows the window to another display.
    private var screenObserver: (any NSObjectProtocol)?

    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { false }

    override func becomeFirstResponder() -> Bool {
      let accepted = super.becomeFirstResponder()
      if accepted {
        focused = true
        controller?.setFocused(true)
      }
      return accepted
    }

    override func resignFirstResponder() -> Bool {
      let resigned = super.resignFirstResponder()
      if resigned {
        focused = false
        controller?.setFocused(false)
      }
      return resigned
    }

    // MARK: Size

    override func setFrameSize(_ newSize: NSSize) {
      super.setFrameSize(newSize)
      reportSize()
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      followScreen()
      reportSize()
    }

    /// Tells Ghostty which display the window is on, now and whenever the window moves to
    /// another, so its display link paces frames to that display's refreshes.
    private func followScreen() {
      if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
      screenObserver = nil
      guard let window = unsafe window else { return }
      screenObserver = NotificationCenter.default.addObserver(
        forName: NSWindow.didChangeScreenNotification, object: window, queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated { self?.reportScreen() }
      }
      reportScreen()
    }

    private func reportScreen() {
      guard let screen = unsafe window?.screen,
        let display = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")]
          as? UInt32
      else { return }
      controller?.setDisplay(display)
    }

    override func viewDidChangeBackingProperties() {
      super.viewDidChangeBackingProperties()
      if let window = unsafe window {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.contentsScale = window.backingScaleFactor
        CATransaction.commit()
      }
      reportScreen()
      reportSize()
    }

    private func reportSize() {
      let scale = unsafe window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
      controller?.resize(points: bounds.size, scale: scale)
    }

    // MARK: Keyboard

    override func keyDown(with event: NSEvent) {
      guard let controller, unsafe controller.surface != nil else {
        interpretKeyEvents([event])
        return
      }
      let action = event.isARepeat ? GHOSTTY_ACTION_REPEAT : GHOSTTY_ACTION_PRESS
      let hadMarkedText = markedText.length > 0
      keyText = []
      interpretingKeyDown = true
      defer {
        interpretingKeyDown = false
        keyText = []
      }
      interpretKeyEvents([event])
      syncPreedit(clearIfNeeded: hadMarkedText)
      let composing = markedText.length > 0 || hadMarkedText
      if !keyText.isEmpty {
        for text in keyText {
          send(action, event: event, text: text, composing: false)
        }
      } else {
        send(action, event: event, text: event.ghosttyCharacters, composing: composing)
      }
    }

    override func keyUp(with event: NSEvent) {
      send(GHOSTTY_ACTION_RELEASE, event: event, text: nil, composing: false)
    }

    override func flagsChanged(with event: NSEvent) {
      let modifier: NSEvent.ModifierFlags
      switch event.keyCode {
      case 0x39: modifier = .capsLock
      case 0x38, 0x3C: modifier = .shift
      case 0x3B, 0x3E: modifier = .control
      case 0x3A, 0x3D: modifier = .option
      case 0x37, 0x36: modifier = .command
      default: return
      }
      guard !hasMarkedText() else { return }
      let action =
        event.modifierFlags.contains(modifier) ? GHOSTTY_ACTION_PRESS : GHOSTTY_ACTION_RELEASE
      send(action, event: event, text: nil, composing: false)
    }

    /// Lets Ghostty's keybindings (Cmd-C, Cmd-V, Cmd-F, Cmd-A, ...) see Command and Control
    /// chords before AppKit turns them into menu commands or `doCommand(by:)`.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
      guard event.type == .keyDown, focused,
        !event.modifierFlags.isDisjoint(with: [.command, .control])
      else { return false }
      // Command-F takes the selection, which Ghostty's own binding wouldn't.
      if Self.isFind(event) {
        controller?.startSearch()
        return true
      }
      guard isBinding(event) else { return false }
      keyDown(with: event)
      return true
    }

    /// Command-F alone.
    static func isFind(_ event: NSEvent) -> Bool {
      event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command
        && event.charactersIgnoringModifiers?.lowercased() == "f"
    }

    /// Whether Ghostty's configuration binds this key, which leaves all others to the app's menus.
    func isBinding(_ event: NSEvent) -> Bool {
      guard let surface = unsafe controller?.surface else { return false }
      var key = unsafe event.ghosttyKeyEvent(GHOSTTY_ACTION_PRESS)
      var flags = ghostty_binding_flags_e(0)
      return (event.ghosttyCharacters ?? "").withCString { pointer in
        unsafe key.text = pointer
        return unsafe ghostty_surface_key_is_binding(surface, key, &flags)
      }
    }

    func send(
      _ action: ghostty_input_action_e, event: NSEvent, text: String?, composing: Bool
    ) {
      guard let surface = unsafe controller?.surface else { return }
      var key = unsafe event.ghosttyKeyEvent(action)
      unsafe key.composing = composing
      if let text, !text.isEmpty, let first = text.unicodeScalars.first, first.value >= 0x20 {
        text.withCString { pointer in
          unsafe key.text = pointer
          unsafe ghostty_surface_key(surface, key)
        }
      } else {
        unsafe ghostty_surface_key(surface, key)
      }
    }

    func syncPreedit(clearIfNeeded: Bool) {
      guard let surface = unsafe controller?.surface else { return }
      if markedText.length > 0 {
        let text = markedText.string
        text.withCString { pointer in
          unsafe ghostty_surface_preedit(surface, pointer, UInt(text.utf8.count))
        }
      } else if clearIfNeeded {
        unsafe ghostty_surface_preedit(surface, nil, 0)
      }
    }

    override func doCommand(by selector: Selector) {
      // Commands (moveLeft:, insertNewline:, ...) reach the terminal as key events from
      // keyDown; AppKit's text-editing meaning does not apply to a terminal.
    }

    // MARK: Edit menu

    override func menu(for event: NSEvent) -> NSMenu? {
      let menu = NSMenu()
      menu.addItem(withTitle: "Copy", action: #selector(copy(_:)), keyEquivalent: "")
      menu.addItem(withTitle: "Paste", action: #selector(paste(_:)), keyEquivalent: "")
      menu.addItem(.separator())
      menu.addItem(withTitle: "Select All", action: #selector(selectAll(_:)), keyEquivalent: "")
      menu.addItem(withTitle: "Find…", action: #selector(findTerminal(_:)), keyEquivalent: "")
      return menu
    }

    /// Copies the selection.
    @objc func copy(_ sender: Any?) { controller?.copy() }
    /// Pastes the clipboard.
    @objc func paste(_ sender: Any?) { controller?.paste() }
    /// Selects everything.
    @objc override func selectAll(_ sender: Any?) { controller?.selectAll() }
    /// Opens the find bar.
    @objc func findTerminal(_ sender: Any?) { controller?.startSearch() }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
      switch menuItem.action {
      case #selector(copy(_:)): controller?.hasSelection ?? false
      case #selector(paste(_:)): NSPasteboard.general.string(forType: .string) != nil
      default: true
      }
    }

    // MARK: Feedback

    func setPointerShape(_ shape: ghostty_action_mouse_shape_e) {
      switch shape {
      case GHOSTTY_MOUSE_SHAPE_TEXT: NSCursor.iBeam.set()
      case GHOSTTY_MOUSE_SHAPE_POINTER: NSCursor.pointingHand.set()
      default: NSCursor.arrow.set()
      }
    }

    /// Sounds the bell. A test swaps it so a test run stays quiet.
    var ringBell: @MainActor () -> Void = NSSound.beep

    /// macOS frames come from Ghostty's renderer thread; nothing to schedule.
    @discardableResult
    func requestRender() -> Bool { false }

    /// Nothing to stop on macOS.
    func stopRendering() {}
  }

  /// Mouse buttons, motion and scrolling.
  extension TerminalSurfaceNSView {
    override func updateTrackingAreas() {
      if let trackingArea { removeTrackingArea(trackingArea) }
      let area = NSTrackingArea(
        rect: bounds,
        options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
        owner: self, userInfo: nil)
      addTrackingArea(area)
      trackingArea = area
      super.updateTrackingAreas()
    }

    override func mouseDown(with event: NSEvent) {
      unsafe window?.makeFirstResponder(self)
      button(GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_LEFT, event)
    }

    override func mouseUp(with event: NSEvent) {
      button(GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_LEFT, event)
    }

    override func rightMouseDown(with event: NSEvent) {
      guard let surface = unsafe controller?.surface else { return }
      // A program that captures the mouse gets the click; otherwise show the edit menu.
      if unsafe ghostty_surface_mouse_captured(surface) {
        button(GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_RIGHT, event)
      } else {
        // coverage:off AppKit's edit menu popup; the flow testContextMenuPastesIntoTheShell
        super.rightMouseDown(with: event)
        // coverage:on
      }
    }

    override func rightMouseUp(with event: NSEvent) {
      button(GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_RIGHT, event)
    }

    override func otherMouseDown(with event: NSEvent) {
      button(GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_MIDDLE, event)
    }

    override func otherMouseUp(with event: NSEvent) {
      button(GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_MIDDLE, event)
    }

    override func mouseMoved(with event: NSEvent) {
      guard let surface = unsafe controller?.surface else { return }
      let point = convert(event.locationInWindow, from: nil)
      unsafe ghostty_surface_mouse_pos(
        surface, point.x, frame.height - point.y, ghosttyMods(event.modifierFlags))
    }

    override func mouseDragged(with event: NSEvent) { mouseMoved(with: event) }
    override func rightMouseDragged(with event: NSEvent) { mouseMoved(with: event) }
    override func otherMouseDragged(with event: NSEvent) { mouseMoved(with: event) }

    override func scrollWheel(with event: NSEvent) {
      guard let surface = unsafe controller?.surface else { return }
      var deltaX = event.scrollingDeltaX
      var deltaY = event.scrollingDeltaY
      let precise = event.hasPreciseScrollingDeltas
      if precise {
        // Ghostty's macOS app doubles precise deltas; it reads better at terminal line heights.
        deltaX *= 2
        deltaY *= 2
      }
      var mods: Int32 = precise ? 1 : 0
      mods |= Int32(momentum(event.momentumPhase)) << 1
      unsafe ghostty_surface_mouse_scroll(surface, deltaX, deltaY, mods)
    }

    func button(
      _ state: ghostty_input_mouse_state_e, _ button: ghostty_input_mouse_button_e, _ event: NSEvent
    ) {
      guard let surface = unsafe controller?.surface else { return }
      mouseMoved(with: event)
      unsafe ghostty_surface_mouse_button(surface, state, button, ghosttyMods(event.modifierFlags))
    }

    func momentum(_ phase: NSEvent.Phase) -> UInt32 {
      switch phase {
      case .began: GHOSTTY_MOUSE_MOMENTUM_BEGAN.rawValue
      case .stationary: GHOSTTY_MOUSE_MOMENTUM_STATIONARY.rawValue
      case .changed: GHOSTTY_MOUSE_MOMENTUM_CHANGED.rawValue
      case .ended: GHOSTTY_MOUSE_MOMENTUM_ENDED.rawValue
      case .cancelled: GHOSTTY_MOUSE_MOMENTUM_CANCELLED.rawValue
      case .mayBegin: GHOSTTY_MOUSE_MOMENTUM_MAY_BEGIN.rawValue
      default: GHOSTTY_MOUSE_MOMENTUM_NONE.rawValue
      }
    }
  }

  /// IME support: marked text becomes Ghostty preedit; committed text is typed.
  extension TerminalSurfaceNSView: NSTextInputClient {
    func insertText(_ string: Any, replacementRange: NSRange) {
      let text: String
      if let attributed = string as? NSAttributedString {
        text = attributed.string
      } else if let plain = string as? String {
        text = plain
      } else {
        return
      }
      unmarkText()
      if interpretingKeyDown {
        keyText.append(text)
      } else {
        controller?.type(text)
      }
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
      if let attributed = string as? NSAttributedString {
        markedText = NSMutableAttributedString(attributedString: attributed)
      } else if let plain = string as? String {
        markedText = NSMutableAttributedString(string: plain)
      }
      if !interpretingKeyDown { syncPreedit(clearIfNeeded: true) }
    }

    func unmarkText() {
      guard markedText.length > 0 else { return }
      markedText.mutableString.setString("")
      syncPreedit(clearIfNeeded: true)
    }

    func selectedRange() -> NSRange { NSRange(location: NSNotFound, length: 0) }

    func markedRange() -> NSRange {
      markedText.length > 0
        ? NSRange(location: 0, length: markedText.length) : NSRange(location: NSNotFound, length: 0)
    }

    func hasMarkedText() -> Bool { markedText.length > 0 }

    func attributedSubstring(
      forProposedRange range: NSRange, actualRange: NSRangePointer?
    ) -> NSAttributedString? { nil }

    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }

    func characterIndex(for point: NSPoint) -> Int { 0 }

    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
      guard let surface = unsafe controller?.surface, let window = unsafe window else {
        return .zero
      }
      var originX = 0.0
      var originY = 0.0
      var width = 0.0
      var height = 0.0
      unsafe ghostty_surface_ime_point(surface, &originX, &originY, &width, &height)
      // Ghostty reports a top-left origin in view points; AppKit wants screen coordinates.
      let viewRect = NSRect(
        x: originX, y: frame.height - originY, width: width, height: max(height, 1))
      return window.convertToScreen(convert(viewRect, to: nil))
    }
  }

  /// Ghostty modifier bits for AppKit flags.
  func ghosttyMods(_ flags: NSEvent.ModifierFlags) -> ghostty_input_mods_e {
    var mods = GHOSTTY_MODS_NONE.rawValue
    if flags.contains(.shift) { mods |= GHOSTTY_MODS_SHIFT.rawValue }
    if flags.contains(.control) { mods |= GHOSTTY_MODS_CTRL.rawValue }
    if flags.contains(.option) { mods |= GHOSTTY_MODS_ALT.rawValue }
    if flags.contains(.command) { mods |= GHOSTTY_MODS_SUPER.rawValue }
    if flags.contains(.capsLock) { mods |= GHOSTTY_MODS_CAPS.rawValue }
    let raw = flags.rawValue
    if raw & UInt(NX_DEVICERSHIFTKEYMASK) != 0 { mods |= GHOSTTY_MODS_SHIFT_RIGHT.rawValue }
    if raw & UInt(NX_DEVICERCTLKEYMASK) != 0 { mods |= GHOSTTY_MODS_CTRL_RIGHT.rawValue }
    if raw & UInt(NX_DEVICERALTKEYMASK) != 0 { mods |= GHOSTTY_MODS_ALT_RIGHT.rawValue }
    if raw & UInt(NX_DEVICERCMDKEYMASK) != 0 { mods |= GHOSTTY_MODS_SUPER_RIGHT.rawValue }
    return ghostty_input_mods_e(rawValue: mods)
  }

  extension NSEvent {
    /// A Ghostty key event without text. The caller sets `text` for the call's duration.
    func ghosttyKeyEvent(_ action: ghostty_input_action_e) -> ghostty_input_key_s {
      var key = unsafe ghostty_input_key_s()
      unsafe key.action = action
      unsafe key.keycode = UInt32(keyCode)
      unsafe key.text = nil
      unsafe key.composing = false
      unsafe key.mods = ghosttyMods(modifierFlags)
      // Control and Command never produce text on macOS; everything else may have.
      unsafe key.consumed_mods = ghosttyMods(modifierFlags.subtracting([.control, .command]))
      unsafe key.unshifted_codepoint = 0
      if type == .keyDown || type == .keyUp,
        let scalar = characters(byApplyingModifiers: [])?.unicodeScalars.first
      {
        unsafe key.unshifted_codepoint = scalar.value
      }
      return unsafe key
    }

    /// The event's text for Ghostty: control characters are left to Ghostty's own encoder, and
    /// function-key private-use characters are dropped.
    var ghosttyCharacters: String? {
      guard let characters else { return nil }
      if characters.count == 1, let scalar = characters.unicodeScalars.first {
        if scalar.value < 0x20 {
          return self.characters(byApplyingModifiers: modifierFlags.subtracting(.control))
        }
        if (0xF700...0xF8FF).contains(scalar.value) { return nil }
      }
      return characters
    }
  }
#endif
