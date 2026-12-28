// AppKit libghostty surface view with keyboard/IME, mouse, scroll and edit-menu handling.
// Adapted from Ghostty's SurfaceView_AppKit.swift & NSEvent+Extension.swift (MIT).
// See THIRD_PARTY_NOTICES.md.

#if os(macOS)
  import AppKit
  import OmnigentGhosttyKit
  final class TerminalSurfaceNSView: NSView, NSMenuItemValidation {
    weak var controller: TerminalSurfaceController?
    var (interpretingKeyDown, focused) = (false, false)
    var keyText: [String] = []
    var markedText = NSMutableAttributedString()
    var trackingArea: NSTrackingArea?
    var ringBell: @MainActor () -> Void = NSSound.beep
    private var (screenObserver, keyObserver, occlusionObserver): ((any NSObjectProtocol)?, (any NSObjectProtocol)?, (any NSObjectProtocol)?) = (nil, nil, nil)
    private var wheelGlideLink: CADisplayLink?
    private var (pendingWheelPoints, lastWheelTimestamp) = (CGFloat(0), CFTimeInterval(0))
    isolated deinit {
      wheelGlideLink?.invalidate()
      if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
      if let keyObserver { NotificationCenter.default.removeObserver(keyObserver) }
      if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
    }
    var isSurfaceVisible: Bool {
      guard !isHiddenOrHasHiddenAncestor, let window = unsafe window else { return false }
      return window.occlusionState.contains(.visible)
    }
    private var backingScale: CGFloat { unsafe window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2 }
    private static let modifierKeyCodes: [UInt16: NSEvent.ModifierFlags] = [
      0x39: .capsLock, 0x38: .shift, 0x3C: .shift, 0x3B: .control, 0x3E: .control,
      0x3A: .option, 0x3D: .option, 0x37: .command, 0x36: .command,
    ]
    override var acceptsFirstResponder: Bool { true }
    nonisolated override var isFlipped: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func becomeFirstResponder() -> Bool { updateFocus(super.becomeFirstResponder(), true) }
    override func resignFirstResponder() -> Bool { updateFocus(super.resignFirstResponder(), false) }
    private func updateFocus(_ changed: Bool, _ isFocused: Bool) -> Bool {
      if changed {
        focused = isFocused
        controller?.setFocused(isFocused)
      }
      return changed
    }
    private func focusSurface() {
      guard let window = unsafe window else { return }
      if window.firstResponder !== self {
        window.makeFirstResponder(self)
      } else if !focused || controller?.hasKeyboardFocus != true {
        focused = true
        controller?.setFocused(true)
      }
    }
    private func syncFocusWithWindow() {
      let isFirstResponder = unsafe window?.firstResponder === self
      if focused != isFirstResponder || (controller != nil && controller?.hasKeyboardFocus != isFirstResponder) {
        focused = isFirstResponder
        controller?.setFocused(isFirstResponder)
      }
    }
    override func setFrameSize(_ newSize: NSSize) {
      super.setFrameSize(newSize)
      reportSize()
    }
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if unsafe window == nil { stopWheelGlide() }
      syncFocusWithWindow()
      followScreen()
      reportSize()
      reportVisibility()
    }
    override func viewDidHide() {
      super.viewDidHide()
      reportVisibility()
    }
    override func viewDidUnhide() {
      super.viewDidUnhide()
      reportVisibility()
    }
    func reportVisibility() { controller?.setVisible(isSurfaceVisible) }
    private func followScreen() {
      if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
      if let keyObserver { NotificationCenter.default.removeObserver(keyObserver) }
      if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
      (screenObserver, keyObserver, occlusionObserver) = (nil, nil, nil)
      guard let window = unsafe window else { return }
      screenObserver = NotificationCenter.default.addObserver(
        forName: NSWindow.didChangeScreenNotification, object: window, queue: .main
      ) { [weak self] _ in MainActor.assumeIsolated { self?.reportScreen() } }
      keyObserver = NotificationCenter.default.addObserver(
        forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated {
          self?.reportScreen()
          self?.syncFocusWithWindow()
        }
      }
      occlusionObserver = NotificationCenter.default.addObserver(
        forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
      ) { [weak self] _ in MainActor.assumeIsolated { self?.reportVisibility() } }
      reportScreen()
    }
    private func reportScreen() {
      if let display = unsafe window?.screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32 {
        controller?.setDisplay(display)
      }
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
    private func reportSize() { controller?.resize(points: bounds.size, scale: backingScale) }
    override func keyDown(with event: NSEvent) {
      guard let controller, unsafe controller.surface != nil else {
        interpretKeyEvents([event])
        return
      }
      let (action, hadMarked) = (event.isARepeat ? GHOSTTY_ACTION_REPEAT : GHOSTTY_ACTION_PRESS, markedText.length > 0)
      (keyText, interpretingKeyDown) = ([], true)
      defer { (interpretingKeyDown, keyText) = (false, []) }
      interpretKeyEvents([event])
      syncPreedit(clearIfNeeded: hadMarked)
      if !keyText.isEmpty {
        for text in keyText { send(action, event: event, text: text, composing: false) }
      } else {
        send(action, event: event, text: event.ghosttyCharacters, composing: markedText.length > 0 || hadMarked)
      }
    }
    override func keyUp(with event: NSEvent) { send(GHOSTTY_ACTION_RELEASE, event: event, text: nil, composing: false) }
    override func flagsChanged(with event: NSEvent) {
      guard let mod = Self.modifierKeyCodes[event.keyCode], !hasMarkedText() else { return }
      send(event.modifierFlags.contains(mod) ? GHOSTTY_ACTION_PRESS : GHOSTTY_ACTION_RELEASE, event: event, text: nil, composing: false)
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
      guard event.type == .keyDown, focused, !event.modifierFlags.isDisjoint(with: [.command, .control]) else { return false }
      if Self.isFind(event) {
        controller?.startSearch()
        return true
      }
      guard isBinding(event) else { return false }
      keyDown(with: event)
      return true
    }
    static func isFind(_ event: NSEvent) -> Bool {
      event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command
        && event.charactersIgnoringModifiers?.lowercased() == "f"
    }
    func isBinding(_ event: NSEvent) -> Bool {
      guard let surf = unsafe controller?.surface else { return false }
      var (key, flags) = (unsafe event.ghosttyKeyEvent(GHOSTTY_ACTION_PRESS), ghostty_binding_flags_e(0))
      return (event.ghosttyCharacters ?? "").withCString {
        unsafe key.text = $0
        return unsafe ghostty_surface_key_is_binding(surf, key, &flags)
      }
    }
    func send(_ action: ghostty_input_action_e, event: NSEvent, text: String?, composing: Bool) {
      var key = unsafe event.ghosttyKeyEvent(action)
      unsafe key.composing = composing
      unsafe controller?.sendKey(key, text: text.flatMap { ($0.unicodeScalars.first?.value ?? 0) >= 0x20 ? $0 : nil })
    }
    func syncPreedit(clearIfNeeded: Bool) {
      if markedText.length > 0 { controller?.setPreedit(markedText.string) }
      else if clearIfNeeded { controller?.setPreedit(nil) }
    }
    override func doCommand(by selector: Selector) {}
    override func menu(for event: NSEvent) -> NSMenu? {
      let menu = NSMenu()
      menu.addItem(withTitle: "Copy", action: #selector(copy(_:)), keyEquivalent: "")
      menu.addItem(withTitle: "Paste", action: #selector(paste(_:)), keyEquivalent: "")
      menu.addItem(.separator())
      menu.addItem(withTitle: "Select All", action: #selector(selectAll(_:)), keyEquivalent: "")
      menu.addItem(withTitle: "Find…", action: #selector(findTerminal(_:)), keyEquivalent: "")
      return menu
    }
    @objc func copy(_ sender: Any?) { controller?.copy() }
    @objc func paste(_ sender: Any?) { controller?.perform("paste_from_clipboard") }
    @objc override func selectAll(_ sender: Any?) { controller?.selectAll() }
    @objc func findTerminal(_ sender: Any?) { controller?.startSearch() }
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
      switch menuItem.action {
      case #selector(copy(_:)): controller?.hasSelection ?? false
      case #selector(paste(_:)): NSPasteboard.general.string(forType: .string) != nil
      default: true
      }
    }
    func setPointerShape(_ shape: ghostty_action_mouse_shape_e) {
      let cursor: NSCursor =
        switch shape {
        case GHOSTTY_MOUSE_SHAPE_TEXT: .iBeam
        case GHOSTTY_MOUSE_SHAPE_POINTER: .pointingHand
        default: .arrow
        }
      cursor.set()
    }
    @discardableResult func requestRender() -> Bool { false }
    func stopRendering() { stopWheelGlide() }
    override func updateTrackingAreas() {
      if let trackingArea { removeTrackingArea(trackingArea) }
      let area = NSTrackingArea(
        rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
        owner: self, userInfo: nil)
      addTrackingArea(area)
      trackingArea = area
      super.updateTrackingAreas()
    }
    override func mouseDown(with event: NSEvent) {
      focusSurface()
      mouse(true, GHOSTTY_MOUSE_LEFT, event)
    }
    override func mouseUp(with event: NSEvent) { mouse(false, GHOSTTY_MOUSE_LEFT, event) }
    override func rightMouseDown(with event: NSEvent) {
      focusSurface()
      guard let surf = unsafe controller?.surface else { return }
      if unsafe ghostty_surface_mouse_captured(surf) { mouse(true, GHOSTTY_MOUSE_RIGHT, event) } else {
        // coverage:off AppKit's edit menu popup; the flow testContextMenuPastesIntoTheShell
        super.rightMouseDown(with: event)
        // coverage:on
      }
    }
    override func rightMouseUp(with event: NSEvent) { mouse(false, GHOSTTY_MOUSE_RIGHT, event) }
    override func otherMouseDown(with event: NSEvent) {
      focusSurface()
      mouse(true, GHOSTTY_MOUSE_MIDDLE, event)
    }
    override func otherMouseUp(with event: NSEvent) { mouse(false, GHOSTTY_MOUSE_MIDDLE, event) }
    override func mouseMoved(with event: NSEvent) {
      guard let surf = unsafe controller?.surface else { return }
      let point = convert(event.locationInWindow, from: nil)
      let scrollOffset = controller?.activeSmoothScrollOffsetPoints(scale: backingScale) ?? 0
      unsafe ghostty_surface_mouse_pos(surf, point.x, frame.height - point.y + scrollOffset, ghosttyMods(event.modifierFlags))
    }
    override func mouseDragged(with event: NSEvent) { mouseMoved(with: event) }
    override func rightMouseDragged(with event: NSEvent) { mouseMoved(with: event) }
    override func otherMouseDragged(with event: NSEvent) { mouseMoved(with: event) }
    override func scrollWheel(with event: NSEvent) {
      guard let controller, let surf = unsafe controller.surface else { return }
      let precise = event.hasPreciseScrollingDeltas
      if precise {
        stopWheelGlide()
        if event.scrollingDeltaY != 0, controller.smoothScroll(deltaPointsY: event.scrollingDeltaY, scale: backingScale) { return }
      } else if event.scrollingDeltaY != 0, controller.canSmoothScroll() {
        let raw = event.scrollingDeltaY
        let step = (raw > 0 ? max(raw, 1) : min(raw, -1)) * controller.cellHeightPoints(scale: backingScale) * 3
        if pendingWheelPoints != 0, (pendingWheelPoints > 0) != (step > 0) { pendingWheelPoints = 0 }
        pendingWheelPoints += step
        startWheelGlide()
        return
      } else { stopWheelGlide() }
      let scale: CGFloat = precise ? 2 : 1
      let mods = (precise ? Int32(1) : 0) | (Int32(momentum(event.momentumPhase)) << 1)
      unsafe ghostty_surface_mouse_scroll(surf, event.scrollingDeltaX * scale, event.scrollingDeltaY * scale, mods)
      controller.requestUnfocusedScrollRender()
    }
    private func startWheelGlide() {
      guard wheelGlideLink == nil, unsafe window != nil else { return }
      let link = displayLink(target: self, selector: #selector(stepWheelGlide(_:)))
      (lastWheelTimestamp, wheelGlideLink) = (0, link)
      link.add(to: .main, forMode: .common)
    }
    private func stopWheelGlide() {
      wheelGlideLink?.invalidate()
      (wheelGlideLink, pendingWheelPoints, lastWheelTimestamp) = (nil, 0, 0)
    }
    @objc private func stepWheelGlide(_ link: CADisplayLink) {
      guard let controller, pendingWheelPoints != 0 else {
        stopWheelGlide()
        return
      }
      let dt = lastWheelTimestamp > 0 ? min(0.05, max(0.001, link.timestamp - lastWheelTimestamp)) : 1.0 / 60.0
      lastWheelTimestamp = link.timestamp
      let step: CGFloat
      if abs(pendingWheelPoints) < 0.35 { (step, pendingWheelPoints) = (pendingWheelPoints, 0) } else {
        step = pendingWheelPoints * CGFloat(1 - exp(-dt * 24))
        pendingWheelPoints -= step
      }
      if !controller.smoothScroll(deltaPointsY: step, scale: backingScale) || pendingWheelPoints == 0 { stopWheelGlide() }
    }
    private func mouse(_ pressed: Bool, _ kind: ghostty_input_mouse_button_e, _ event: NSEvent) {
      guard let surf = unsafe controller?.surface else { return }
      mouseMoved(with: event)
      unsafe ghostty_surface_mouse_button(
        surf, pressed ? GHOSTTY_MOUSE_PRESS : GHOSTTY_MOUSE_RELEASE, kind, ghosttyMods(event.modifierFlags))
    }
    private func momentum(_ phase: NSEvent.Phase) -> UInt32 {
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
  extension TerminalSurfaceNSView: NSTextInputClient {
    func insertText(_ string: Any, replacementRange: NSRange) {
      guard let text = (string as? NSAttributedString)?.string ?? (string as? String) else { return }
      unmarkText()
      if interpretingKeyDown { keyText.append(text) } else { controller?.type(text) }
    }
    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
      if let attributed = string as? NSAttributedString { markedText = NSMutableAttributedString(attributedString: attributed) }
      else if let plain = string as? String { markedText = NSMutableAttributedString(string: plain) }
      if !interpretingKeyDown { syncPreedit(clearIfNeeded: true) }
    }
    func unmarkText() {
      guard markedText.length > 0 else { return }
      markedText.mutableString.setString("")
      syncPreedit(clearIfNeeded: true)
    }
    func selectedRange() -> NSRange { NSRange(location: NSNotFound, length: 0) }
    func markedRange() -> NSRange { NSRange(location: markedText.length > 0 ? 0 : NSNotFound, length: markedText.length) }
    func hasMarkedText() -> Bool { markedText.length > 0 }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func characterIndex(for point: NSPoint) -> Int { 0 }
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
      guard let rect = controller?.imePoint(), let window = unsafe window else { return .zero }
      let viewRect = NSRect(x: rect.minX, y: frame.height - rect.minY, width: rect.width, height: max(rect.height, 1))
      return window.convertToScreen(convert(viewRect, to: nil))
    }
  }
  func ghosttyMods(_ flags: NSEvent.ModifierFlags) -> ghostty_input_mods_e {
    var mods = packGhosttyMods(flags, [
      (.shift, GHOSTTY_MODS_SHIFT), (.control, GHOSTTY_MODS_CTRL), (.option, GHOSTTY_MODS_ALT),
      (.command, GHOSTTY_MODS_SUPER), (.capsLock, GHOSTTY_MODS_CAPS),
    ])
    let right: [(UInt, ghostty_input_mods_e)] = [
      (UInt(NX_DEVICERSHIFTKEYMASK), GHOSTTY_MODS_SHIFT_RIGHT), (UInt(NX_DEVICERCTLKEYMASK), GHOSTTY_MODS_CTRL_RIGHT),
      (UInt(NX_DEVICERALTKEYMASK), GHOSTTY_MODS_ALT_RIGHT), (UInt(NX_DEVICERCMDKEYMASK), GHOSTTY_MODS_SUPER_RIGHT),
    ]
    for (mask, bit) in right where flags.rawValue & mask != 0 { mods |= bit.rawValue }
    return ghostty_input_mods_e(rawValue: mods)
  }
  extension NSEvent {
    func ghosttyKeyEvent(_ action: ghostty_input_action_e) -> ghostty_input_key_s {
      let codepoint = type == .keyDown || type == .keyUp ? (characters(byApplyingModifiers: [])?.unicodeScalars.first?.value ?? 0) : 0
      return unsafe makeGhosttyKey(
        action: action, keycode: UInt32(keyCode), mods: ghosttyMods(modifierFlags),
        consumed: ghosttyMods(modifierFlags.subtracting([.control, .command])), codepoint: codepoint)
    }
    var ghosttyCharacters: String? {
      guard let characters else { return nil }
      if characters.count == 1, let scalar = characters.unicodeScalars.first {
        if scalar.value < 0x20 { return self.characters(byApplyingModifiers: modifierFlags.subtracting(.control)) }
        if (0xF700...0xF8FF).contains(scalar.value) { return nil }
      }
      return characters
    }
  }
#endif
