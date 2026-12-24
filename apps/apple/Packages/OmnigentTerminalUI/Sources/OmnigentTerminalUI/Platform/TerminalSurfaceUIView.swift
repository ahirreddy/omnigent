// The UIKit view a libghostty surface renders into, with software and hardware keyboard input,
// IME (marked text), touch scrolling, selection and the edit menu.
//
// The surface sizing follows Ghostty's `macos/Sources/Ghostty/Surface View/SurfaceView_UIKit.swift`
// (MIT License, Copyright (c) 2024 Mitchell Hashimoto, Ghostty contributors). The input handling
// is Omnigent's own. See THIRD_PARTY_NOTICES.md.

#if os(iOS)
  import OmnigentGhosttyKit
  import OmnigentPlatform
  import UIKit

  /// The view a terminal surface renders into. libghostty adds its Metal (IOSurface) layer as a
  /// sublayer; this class feeds it input and size.
  final class TerminalSurfaceUIView: UIView, UIKeyInput, UITextInputTraits {
    weak var controller: TerminalSurfaceController?

    /// The text the IME is composing. It is shown as Ghostty preedit, never sent until committed.
    var markedText = ""
    var markedSelection = NSRange(location: 0, length: 0)
    var heldKeys: [UIKeyboardHIDUsage: UInt32] = [:]
    var lastPan = CGPoint.zero
    var momentum: CADisplayLink?
    var coast = TerminalMomentum(velocity: 0)
    var selecting = false
    var displayLink: CADisplayLink?
    var renderPending = false
    var blinkTimer: Timer?
    lazy var editMenu = UIEditMenuInteraction(delegate: self)
    lazy var accessoryBar = TerminalAccessoryBar(
      frame: CGRect(x: 0, y: 0, width: 320, height: 44))

    override init(frame: CGRect) {
      super.init(frame: frame)
      isMultipleTouchEnabled = true
      addInteraction(editMenu)
      let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
      addGestureRecognizer(tap)
      let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
      pan.maximumNumberOfTouches = 1
      pan.delegate = self
      addGestureRecognizer(pan)
      let press = UILongPressGestureRecognizer(target: self, action: #selector(longPressed(_:)))
      press.minimumPressDuration = 0.35
      addGestureRecognizer(press)
      accessoryBar.onKey = { [weak self] key in self?.accessoryKey(key) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
      nil
    }

    // MARK: Size and focus

    override func layoutSubviews() {
      super.layoutSubviews()
      for sublayer in layer.sublayers ?? [] { sublayer.frame = bounds }
      controller?.resize(points: bounds.size, scale: traitCollection.displayScale)
    }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      controller?.resize(points: bounds.size, scale: traitCollection.displayScale)
      if window != nil {
        requestRender()
      } else {
        stopMomentum()
        displayLink?.isPaused = true
      }
    }

    override var canBecomeFirstResponder: Bool { true }

    override func becomeFirstResponder() -> Bool {
      let became = super.becomeFirstResponder()
      if became {
        controller?.setFocused(true)
        updateBlinkTimer(focused: true)
        requestRender()
      }
      return became
    }

    override func resignFirstResponder() -> Bool {
      let resigned = super.resignFirstResponder()
      if resigned {
        controller?.setFocused(false)
        updateBlinkTimer(focused: false)
        requestRender()
      }
      return resigned
    }

    override var inputAccessoryView: UIView? { accessoryBar }

    // MARK: Hardware keyboard

    /// Keys that never produce text (arrows, Escape, function keys) and chords with Control,
    /// Option or Command go straight to Ghostty's encoder, so the program's keyboard mode applies.
    /// Plain text keys go through the text input system so IMEs can compose.
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
      var unhandled: Set<UIPress> = []
      for press in presses {
        guard let key = press.key, markedText.isEmpty, encodeDirectly(key) else {
          unhandled.insert(press)
          continue
        }
        send(key, action: GHOSTTY_ACTION_PRESS)
      }
      if !unhandled.isEmpty { super.pressesBegan(unhandled, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
      var unhandled: Set<UIPress> = []
      for press in presses {
        guard let key = press.key, heldKeys[key.keyCode] != nil else {
          unhandled.insert(press)
          continue
        }
        send(key, action: GHOSTTY_ACTION_RELEASE)
      }
      if !unhandled.isEmpty { super.pressesEnded(unhandled, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
      pressesEnded(presses, with: event)
    }

    private func encodeDirectly(_ key: UIKey) -> Bool {
      if !key.modifierFlags.isDisjoint(with: [.control, .alternate, .command]) { return true }
      let scalar = key.charactersIgnoringModifiers.unicodeScalars.first?.value ?? 0
      // Empty, control characters and the private-use function-key range produce no text.
      return key.characters.isEmpty || scalar < 0x20 || scalar == 0x7F
        || (0xF700...0xF8FF).contains(scalar)
    }

    private func send(_ key: UIKey, action: ghostty_input_action_e) {
      guard let surface = unsafe controller?.surface,
        let macCode = HIDKeyCodes.macKeyCode[key.keyCode.rawValue]
      else { return }
      if action == GHOSTTY_ACTION_RELEASE {
        heldKeys[key.keyCode] = nil
      } else {
        heldKeys[key.keyCode] = macCode
      }
      var event = unsafe ghostty_input_key_s()
      unsafe event.action = action
      unsafe event.keycode = macCode
      unsafe event.mods = ghosttyMods(key.modifierFlags)
      unsafe event.consumed_mods = ghosttyMods(key.modifierFlags.subtracting([.control, .command]))
      unsafe event.unshifted_codepoint =
        key.charactersIgnoringModifiers.unicodeScalars.first?.value ?? 0
      unsafe event.composing = false
      let text = key.characters
      let first = text.unicodeScalars.first?.value ?? 0
      if action != GHOSTTY_ACTION_RELEASE, !text.isEmpty, first >= 0x20, first != 0x7F,
        !(0xF700...0xF8FF).contains(first)
      {
        text.withCString { pointer in
          unsafe event.text = pointer
          unsafe ghostty_surface_key(surface, event)
        }
      } else {
        unsafe event.text = nil
        unsafe ghostty_surface_key(surface, event)
      }
    }

    // MARK: Accessory row

    private func accessoryKey(_ key: TerminalAccessoryBar.Key) {
      guard let controller else { return }
      switch key {
      case .special(let special):
        controller.press(special, modifiers: accessoryBar.takeModifiers())
      case .text(let text):
        let modifiers = accessoryBar.takeModifiers()
        if modifiers.contains(.control), let code = Self.letterKeyCode(text) {
          pressLetter(code: code, character: text, modifiers: modifiers)
        } else {
          controller.type(text)
        }
      case .paste:
        controller.paste()
      case .dismissKeyboard:
        _ = resignFirstResponder()
      }
    }

    /// The macOS keycode for an ASCII letter, which Control chords need.
    static func letterKeyCode(_ text: String) -> UInt32? {
      guard text.count == 1, let scalar = text.lowercased().unicodeScalars.first,
        (UInt32(UInt8(ascii: "a"))...UInt32(UInt8(ascii: "z"))).contains(scalar.value)
      else { return nil }
      let usage = 0x04 + Int(scalar.value - UInt32(UInt8(ascii: "a")))
      return HIDKeyCodes.macKeyCode[usage]
    }

    private func pressLetter(code: UInt32, character: String, modifiers: TerminalModifiers) {
      guard let surface = unsafe controller?.surface else { return }
      var event = unsafe ghostty_input_key_s()
      unsafe event.keycode = code
      unsafe event.mods = modifiers.ghostty
      unsafe event.consumed_mods = GHOSTTY_MODS_NONE
      unsafe event.unshifted_codepoint = character.unicodeScalars.first?.value ?? 0
      unsafe event.composing = false
      unsafe event.text = nil
      unsafe event.action = GHOSTTY_ACTION_PRESS
      unsafe ghostty_surface_key(surface, event)
      unsafe event.action = GHOSTTY_ACTION_RELEASE
      unsafe ghostty_surface_key(surface, event)
    }

    // MARK: UIKeyInput

    var hasText: Bool { true }

    func insertText(_ text: String) {
      guard let controller else { return }
      let modifiers = accessoryBar.takeModifiers()
      if text == "\n" {
        controller.press(.enter, modifiers: modifiers)
      } else if modifiers.contains(.control), let code = Self.letterKeyCode(text) {
        pressLetter(code: code, character: text, modifiers: modifiers)
      } else {
        controller.type(text)
      }
    }

    func deleteBackward() {
      controller?.press(.backspace, modifiers: accessoryBar.takeModifiers())
    }

    // MARK: UITextInputTraits

    var autocorrectionType: UITextAutocorrectionType = .no
    var autocapitalizationType: UITextAutocapitalizationType = .none
    var spellCheckingType: UITextSpellCheckingType = .no
    var smartQuotesType: UITextSmartQuotesType = .no
    var smartDashesType: UITextSmartDashesType = .no
    var smartInsertDeleteType: UITextSmartInsertDeleteType = .no
    var inlinePredictionType: UITextInlinePredictionType = .no
    var keyboardType: UIKeyboardType = .asciiCapable
    var returnKeyType: UIReturnKeyType = .default

    // MARK: UITextInput (marked text only)
    //
    // The document UIKit sees is only the text being composed. Committed text goes to the
    // terminal immediately, so there is nothing else to edit or select.

    weak var inputDelegate: (any UITextInputDelegate)?
    lazy var tokenizer: any UITextInputTokenizer = UITextInputStringTokenizer(textInput: self)
    // UITextInput requires this optional dictionary; the terminal styles preedit itself.
    // swiftlint:disable:next discouraged_optional_collection
    var markedTextStyle: [NSAttributedString.Key: Any]?

    // MARK: Feedback

    func setPointerShape(_ shape: ghostty_action_mouse_shape_e) {}

    func ringBell() {
      UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    // MARK: Frames
    //
    // On iOS the fork renders in "external drain" mode: Ghostty never presents on its own
    // thread. When it has a frame it emits GHOSTTY_ACTION_RENDER, and the embedder calls
    // ghostty_surface_render_now on the main thread, here from a display link so bursts of
    // output coalesce into one frame per refresh. While focused, a slow tick keeps the cursor
    // blinking.

    /// Schedules one frame on the next display refresh. Returns true: the request is accepted.
    @discardableResult
    func requestRender() -> Bool {
      renderPending = true
      guard window != nil else { return true }
      if displayLink == nil {
        let link = CADisplayLink(target: self, selector: #selector(displayTick(_:)))
        link.preferredFrameRateRange = DisplayCadence.interactive
        link.add(to: .main, forMode: .common)
        displayLink = link
      }
      displayLink?.isPaused = false
      return true
    }

    @objc private func displayTick(_ link: CADisplayLink) {
      guard renderPending else {
        link.isPaused = true
        return
      }
      renderPending = false
      controller?.renderNow()
    }

    private func updateBlinkTimer(focused: Bool) {
      blinkTimer?.invalidate()
      blinkTimer = nil
      guard focused else { return }
      let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
        MainActor.assumeIsolated { _ = self?.requestRender() }
      }
      RunLoop.main.add(timer, forMode: .common)
      blinkTimer = timer
    }

    /// Stops frame scheduling for good; the surface is about to be freed.
    func stopRendering() {
      stopMomentum()
      displayLink?.invalidate()
      displayLink = nil
      blinkTimer?.invalidate()
      blinkTimer = nil
      renderPending = false
    }
  }

  // UITextInput over the composing (marked) text only. Committed text goes to the terminal
  // immediately, so there is nothing else to edit or select.
  extension TerminalSurfaceUIView: UITextInput {
    var selectedTextRange: UITextRange? {
      get {
        TerminalTextRange(
          markedSelection.location, markedSelection.location + markedSelection.length)
      }
      set {
        guard let range = newValue as? TerminalTextRange else { return }
        markedSelection = NSRange(location: range.lower, length: range.upper - range.lower)
      }
    }

    var markedTextRange: UITextRange? {
      markedText.isEmpty ? nil : TerminalTextRange(0, markedText.utf16.count)
    }

    func setMarkedText(_ markedText: String?, selectedRange: NSRange) {
      self.markedText = markedText ?? ""
      markedSelection = selectedRange
      syncPreedit()
    }

    func unmarkText() {
      guard !markedText.isEmpty else { return }
      let committed = markedText
      markedText = ""
      syncPreedit()
      controller?.type(committed)
    }

    func syncPreedit() {
      guard let surface = unsafe controller?.surface else { return }
      if markedText.isEmpty {
        unsafe ghostty_surface_preedit(surface, nil, 0)
      } else {
        markedText.withCString { pointer in
          unsafe ghostty_surface_preedit(surface, pointer, UInt(markedText.utf8.count))
        }
      }
    }

    var beginningOfDocument: UITextPosition { TerminalTextPosition(0) }
    var endOfDocument: UITextPosition { TerminalTextPosition(markedText.utf16.count) }

    func text(in range: UITextRange) -> String? {
      guard let range = range as? TerminalTextRange else { return nil }
      let utf16 = Array(markedText.utf16)
      let lower = max(0, min(range.lower, utf16.count))
      let upper = max(lower, min(range.upper, utf16.count))
      return String(decoding: utf16[lower..<upper], as: UTF16.self)
    }

    func replace(_ range: UITextRange, withText text: String) {
      insertText(text)
    }

    func textRange(from fromPosition: UITextPosition, to toPosition: UITextPosition) -> UITextRange?
    {
      guard let from = fromPosition as? TerminalTextPosition,
        let to = toPosition as? TerminalTextPosition
      else { return nil }
      return TerminalTextRange(min(from.offset, to.offset), max(from.offset, to.offset))
    }

    func position(from position: UITextPosition, offset: Int) -> UITextPosition? {
      guard let position = position as? TerminalTextPosition else { return nil }
      let target = position.offset + offset
      return (0...markedText.utf16.count).contains(target) ? TerminalTextPosition(target) : nil
    }

    func position(
      from position: UITextPosition, in direction: UITextLayoutDirection, offset: Int
    ) -> UITextPosition? {
      switch direction {
      case .left, .up: self.position(from: position, offset: -offset)
      default: self.position(from: position, offset: offset)
      }
    }

    func compare(_ position: UITextPosition, to other: UITextPosition) -> ComparisonResult {
      let lhs = (position as? TerminalTextPosition)?.offset ?? 0
      let rhs = (other as? TerminalTextPosition)?.offset ?? 0
      return lhs < rhs ? .orderedAscending : (lhs > rhs ? .orderedDescending : .orderedSame)
    }

    func offset(from: UITextPosition, to toPosition: UITextPosition) -> Int {
      ((toPosition as? TerminalTextPosition)?.offset ?? 0)
        - ((from as? TerminalTextPosition)?.offset ?? 0)
    }

    func position(within range: UITextRange, farthestIn direction: UITextLayoutDirection)
      -> UITextPosition?
    {
      switch direction {
      case .left, .up: range.start
      default: range.end
      }
    }

    func characterRange(byExtending position: UITextPosition, in direction: UITextLayoutDirection)
      -> UITextRange?
    {
      guard let end = self.position(from: position, in: direction, offset: 1) else { return nil }
      return textRange(from: position, to: end)
    }

    func baseWritingDirection(
      for position: UITextPosition, in direction: UITextStorageDirection
    ) -> NSWritingDirection { .leftToRight }

    func setBaseWritingDirection(_ writingDirection: NSWritingDirection, for range: UITextRange) {}

    /// The composition rectangle: Ghostty's cursor position, so the candidate window sits at the
    /// cursor.
    func firstRect(for range: UITextRange) -> CGRect {
      caretRect(for: range.start)
    }

    func caretRect(for position: UITextPosition) -> CGRect {
      guard let surface = unsafe controller?.surface else { return .zero }
      var originX = 0.0
      var originY = 0.0
      var width = 0.0
      var height = 0.0
      unsafe ghostty_surface_ime_point(surface, &originX, &originY, &width, &height)
      return CGRect(
        x: originX, y: originY - height, width: max(width, 1), height: max(height, 1))
    }

    func selectionRects(for range: UITextRange) -> [UITextSelectionRect] { [] }

    func closestPosition(to point: CGPoint) -> UITextPosition? { endOfDocument }

    func closestPosition(to point: CGPoint, within range: UITextRange) -> UITextPosition? {
      range.end
    }

    func characterRange(at point: CGPoint) -> UITextRange? { nil }
  }

  /// Touch: focus, scrolling through scrollback, selection and the edit menu.
  extension TerminalSurfaceUIView: UIEditMenuInteractionDelegate, UIGestureRecognizerDelegate {
    @objc func tapped(_ recognizer: UITapGestureRecognizer) {
      if !isFirstResponder { _ = becomeFirstResponder() }
      guard let surface = unsafe controller?.surface else { return }
      let hasSelection = unsafe ghostty_surface_has_selection(surface)
      if selecting || hasSelection {
        unsafe ghostty_surface_clear_selection(surface)
        selecting = false
        return
      }
      // A program that tracks the mouse (a TUI's menus) gets the tap as a click.
      if unsafe ghostty_surface_mouse_captured(surface) {
        let point = recognizer.location(in: self)
        unsafe ghostty_surface_mouse_pos(surface, point.x, point.y, GHOSTTY_MODS_NONE)
        unsafe ghostty_surface_mouse_button(
          surface, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_LEFT, GHOSTTY_MODS_NONE)
        unsafe ghostty_surface_mouse_button(
          surface, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_LEFT, GHOSTTY_MODS_NONE)
      }
    }

    @objc func panned(_ recognizer: UIPanGestureRecognizer) {
      switch recognizer.state {
      case .began:
        stopMomentum()
        lastPan = .zero
      case .changed:
        let translation = recognizer.translation(in: self)
        scroll(
          deltaX: translation.x - lastPan.x, deltaY: translation.y - lastPan.y, momentum: false)
        lastPan = translation
      case .ended:
        startMomentum(velocity: recognizer.velocity(in: self).y)
      default:
        break
      }
    }

    /// Scrolls by touch deltas in points: scrollback normally, or wheel reports when the
    /// program tracks the mouse.
    func scroll(deltaX: CGFloat, deltaY: CGFloat, momentum: Bool) {
      guard let surface = unsafe controller?.surface else { return }
      // Precise (pixel) scrolling, with the momentum phase set while coasting.
      var mods: Int32 = 1
      if momentum { mods |= Int32(GHOSTTY_MOUSE_MOMENTUM_CHANGED.rawValue) << 1 }
      unsafe ghostty_surface_mouse_scroll(surface, Double(deltaX), Double(deltaY), mods)
    }

    func startMomentum(velocity: CGFloat) {
      stopMomentum()
      guard window != nil else { return }
      coast = TerminalMomentum(velocity: velocity)
      guard !coast.isFinished else { return }
      let link = CADisplayLink(target: self, selector: #selector(momentumStep(_:)))
      link.preferredFrameRateRange = DisplayCadence.interactive
      link.add(to: .main, forMode: .common)
      momentum = link
    }

    func stopMomentum() {
      momentum?.invalidate()
      momentum = nil
      coast = TerminalMomentum(velocity: 0)
    }

    @objc func momentumStep(_ link: CADisplayLink) {
      let distance = coast.step(timestamp: link.timestamp, target: link.targetTimestamp)
      if distance != 0 { scroll(deltaX: 0, deltaY: distance, momentum: true) }
      if coast.isFinished { stopMomentum() }
    }

    /// Long press selects (Shift forces selection even when a TUI tracks the mouse), drag
    /// extends it, and lifting shows the edit menu.
    @objc func longPressed(_ recognizer: UILongPressGestureRecognizer) {
      guard let surface = unsafe controller?.surface else { return }
      let point = recognizer.location(in: self)
      let shift = GHOSTTY_MODS_SHIFT
      switch recognizer.state {
      case .began:
        selecting = true
        unsafe ghostty_surface_mouse_pos(surface, point.x, point.y, shift)
        unsafe ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_LEFT, shift)
      case .changed:
        unsafe ghostty_surface_mouse_pos(surface, point.x, point.y, shift)
      case .ended, .cancelled:
        unsafe ghostty_surface_mouse_button(
          surface, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_LEFT, shift)
        let configuration = UIEditMenuConfiguration(identifier: nil, sourcePoint: point)
        editMenu.presentEditMenu(with: configuration)
      default:
        break
      }
    }

    func gestureRecognizer(
      _ gestureRecognizer: UIGestureRecognizer,
      shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool { false }

    // MARK: Edit menu

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
      switch action {
      case #selector(copy(_:)): controller?.hasSelection ?? false
      case #selector(paste(_:)): UIPasteboard.general.hasStrings
      case #selector(selectAll(_:)): true
      default: false
      }
    }

    override func copy(_ sender: Any?) {
      controller?.copy()
    }

    override func paste(_ sender: Any?) {
      controller?.paste()
    }

    override func selectAll(_ sender: Any?) {
      controller?.selectAll()
    }
  }

  /// The row above the software keyboard with the keys a terminal needs and iOS keyboards lack:
  /// Escape, sticky Control and Option, Tab, arrows, common symbols, paste and dismiss.
  final class TerminalAccessoryBar: UIInputView {
    /// What a button sends.
    enum Key: Equatable {
      case special(TerminalKey)
      case text(String)
      case paste
      case dismissKeyboard
    }

    var onKey: ((Key) -> Void)?

    private var control = false
    private var option = false
    private let controlButton = UIButton(configuration: .gray())
    private let optionButton = UIButton(configuration: .gray())

    init(frame: CGRect) {
      super.init(frame: frame, inputViewStyle: .keyboard)
      allowsSelfSizing = true
      let scroll = UIScrollView()
      scroll.showsHorizontalScrollIndicator = false
      scroll.translatesAutoresizingMaskIntoConstraints = false
      addSubview(scroll)
      let stack = UIStackView()
      stack.axis = .horizontal
      stack.spacing = 6
      stack.translatesAutoresizingMaskIntoConstraints = false
      scroll.addSubview(stack)
      NSLayoutConstraint.activate([
        scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
        scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
        scroll.topAnchor.constraint(equalTo: topAnchor),
        scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
        heightAnchor.constraint(equalToConstant: 46),
        stack.leadingAnchor.constraint(
          equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 8),
        stack.trailingAnchor.constraint(
          equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -8),
        stack.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
        stack.heightAnchor.constraint(equalToConstant: 34),
      ])
      stack.addArrangedSubview(button("esc", accessibility: "Escape", key: .special(.escape)))
      configureToggle(controlButton, title: "ctrl", accessibility: "Control")
      controlButton.addAction(
        UIAction { [weak self] _ in self?.toggleControl() }, for: .touchUpInside)
      stack.addArrangedSubview(controlButton)
      configureToggle(optionButton, title: "alt", accessibility: "Option")
      optionButton.addAction(
        UIAction { [weak self] _ in self?.toggleOption() }, for: .touchUpInside)
      stack.addArrangedSubview(optionButton)
      stack.addArrangedSubview(button("tab", accessibility: "Tab", key: .special(.tab)))
      stack.addArrangedSubview(
        symbol("arrow.left", accessibility: "Left", key: .special(.arrowLeft)))
      stack.addArrangedSubview(
        symbol("arrow.down", accessibility: "Down", key: .special(.arrowDown)))
      stack.addArrangedSubview(symbol("arrow.up", accessibility: "Up", key: .special(.arrowUp)))
      stack.addArrangedSubview(
        symbol("arrow.right", accessibility: "Right", key: .special(.arrowRight)))
      for text in ["~", "|", "/", "-", "`"] {
        stack.addArrangedSubview(button(text, accessibility: text, key: .text(text)))
      }
      stack.addArrangedSubview(
        symbol("doc.on.clipboard", accessibility: "Paste", key: .paste))
      stack.addArrangedSubview(
        symbol(
          "keyboard.chevron.compact.down", accessibility: "Hide keyboard", key: .dismissKeyboard)
      )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
      nil
    }

    /// The sticky modifiers for the next key, which then release.
    func takeModifiers() -> TerminalModifiers {
      var modifiers: TerminalModifiers = []
      if control { modifiers.insert(.control) }
      if option { modifiers.insert(.option) }
      if control { toggleControl() }
      if option { toggleOption() }
      return modifiers
    }

    private func toggleControl() {
      control.toggle()
      controlButton.configuration = control ? .filled() : .gray()
      controlButton.configuration?.title = "ctrl"
      controlButton.accessibilityValue = control ? "On" : "Off"
    }

    private func toggleOption() {
      option.toggle()
      optionButton.configuration = option ? .filled() : .gray()
      optionButton.configuration?.title = "alt"
      optionButton.accessibilityValue = option ? "On" : "Off"
    }

    private func configureToggle(_ button: UIButton, title: String, accessibility: String) {
      button.configuration?.title = title
      button.accessibilityLabel = accessibility
      button.accessibilityValue = "Off"
      button.accessibilityTraits.insert(.button)
    }

    private func button(_ title: String, accessibility: String, key: Key) -> UIButton {
      var configuration = UIButton.Configuration.gray()
      configuration.title = title
      configuration.contentInsets = NSDirectionalEdgeInsets(
        top: 4, leading: 10, bottom: 4, trailing: 10)
      let button = UIButton(
        configuration: configuration, primaryAction: UIAction { [weak self] _ in self?.onKey?(key) }
      )
      button.accessibilityLabel = accessibility
      return button
    }

    private func symbol(_ name: String, accessibility: String, key: Key) -> UIButton {
      var configuration = UIButton.Configuration.gray()
      configuration.image = UIImage(systemName: name)
      configuration.contentInsets = NSDirectionalEdgeInsets(
        top: 4, leading: 10, bottom: 4, trailing: 10)
      let button = UIButton(
        configuration: configuration, primaryAction: UIAction { [weak self] _ in self?.onKey?(key) }
      )
      button.accessibilityLabel = accessibility
      return button
    }
  }

  /// A position in the composing text: a UTF-16 offset.
  final class TerminalTextPosition: UITextPosition {
    let offset: Int

    init(_ offset: Int) {
      self.offset = offset
    }
  }

  /// A range in the composing text.
  final class TerminalTextRange: UITextRange {
    let lower: Int
    let upper: Int

    init(_ lower: Int, _ upper: Int) {
      self.lower = lower
      self.upper = upper
    }

    override var start: UITextPosition { TerminalTextPosition(lower) }
    override var end: UITextPosition { TerminalTextPosition(upper) }
    override var isEmpty: Bool { lower == upper }
  }

  /// Ghostty modifier bits for UIKit flags.
  func ghosttyMods(_ flags: UIKeyModifierFlags) -> ghostty_input_mods_e {
    var mods = GHOSTTY_MODS_NONE.rawValue
    if flags.contains(.shift) { mods |= GHOSTTY_MODS_SHIFT.rawValue }
    if flags.contains(.control) { mods |= GHOSTTY_MODS_CTRL.rawValue }
    if flags.contains(.alternate) { mods |= GHOSTTY_MODS_ALT.rawValue }
    if flags.contains(.command) { mods |= GHOSTTY_MODS_SUPER.rawValue }
    if flags.contains(.alphaShift) { mods |= GHOSTTY_MODS_CAPS.rawValue }
    return ghostty_input_mods_e(rawValue: mods)
  }
#endif
