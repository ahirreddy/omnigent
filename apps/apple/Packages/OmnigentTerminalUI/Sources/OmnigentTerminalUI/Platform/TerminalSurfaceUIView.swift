// UIKit libghostty surface view with keyboard/IME, touch scrolling, selection and edit menu.
// Surface sizing follows Ghostty's SurfaceView_UIKit.swift (MIT). See THIRD_PARTY_NOTICES.md.

#if os(iOS)
  import OmnigentGhosttyKit
  import OmnigentPlatform
  import QuartzCore
  import UIKit
  final class TerminalSurfaceUIView: UIView, UIKeyInput, UITextInputTraits {
    weak var controller: TerminalSurfaceController?
    var (markedText, markedSelection) = ("", NSRange(location: 0, length: 0))
    var heldKeys: [UIKeyboardHIDUsage: UInt32] = [:]
    var (lastPan, coast, selecting, renderPending) = (CGPoint.zero, TerminalMomentum(velocity: 0), false, false)
    var (momentum, displayLink): (CADisplayLink?, CADisplayLink?) = (nil, nil)
    var blinkTimer: Timer?
    var renderingSuspended = UIApplication.shared.applicationState == .background
    private var lifecycleObservers: [any NSObjectProtocol] = []
    private var visibilityObserver: VisibilityObserver?
    lazy var editMenu = UIEditMenuInteraction(delegate: self)
    lazy var accessoryBar = TerminalAccessoryBar(frame: CGRect(x: 0, y: 0, width: 320, height: 44))
    var autocorrectionType: UITextAutocorrectionType = .no
    var autocapitalizationType: UITextAutocapitalizationType = .none
    var spellCheckingType: UITextSpellCheckingType = .no
    var smartQuotesType: UITextSmartQuotesType = .no
    var smartDashesType: UITextSmartDashesType = .no
    var smartInsertDeleteType: UITextSmartInsertDeleteType = .no
    var inlinePredictionType: UITextInlinePredictionType = .no
    var keyboardType: UIKeyboardType = .asciiCapable
    var returnKeyType: UIReturnKeyType = .default
    weak var inputDelegate: (any UITextInputDelegate)?
    lazy var tokenizer: any UITextInputTokenizer = UITextInputStringTokenizer(textInput: self)
    // UITextInput requires this optional dictionary; the terminal styles preedit itself.
    // swiftlint:disable:next discouraged_optional_collection
    var markedTextStyle: [NSAttributedString.Key: Any]?
    override init(frame: CGRect) {
      super.init(frame: frame)
      isMultipleTouchEnabled = true
      addInteraction(editMenu)
      let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
      (pan.maximumNumberOfTouches, pan.delegate) = (1, self)
      let press = UILongPressGestureRecognizer(target: self, action: #selector(longPressed(_:)))
      press.minimumPressDuration = 0.35
      for recognizer in [UITapGestureRecognizer(target: self, action: #selector(tapped(_:))), pan, press] {
        addGestureRecognizer(recognizer)
      }
      accessoryBar.onKey = { [weak self] in self?.accessoryKey($0) }
      lifecycleObservers = [
        NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
          MainActor.assumeIsolated { self?.suspendRendering() }
        },
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
          MainActor.assumeIsolated { self?.suspendRendering() }
        },
        NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
          MainActor.assumeIsolated { self?.resumeRendering() }
        },
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
          MainActor.assumeIsolated { self?.resumeRendering() }
        },
      ]
      visibilityObserver = VisibilityObserver { [weak self] in self?.syncVisibility() }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    isolated deinit {
      for obs in lifecycleObservers { NotificationCenter.default.removeObserver(obs) }
      visibilityObserver = nil
      stopRendering()
    }
    override var isHidden: Bool {
      didSet { if isHidden != oldValue { syncVisibility() } }
    }
    override func layoutSubviews() {
      super.layoutSubviews()
      guard !renderingSuspended, isVisibleInWindow else { return }
      syncSublayerFrames()
      controller?.resize(points: bounds.size, scale: traitCollection.displayScale)
    }
    override func didMoveToWindow() {
      super.didMoveToWindow()
      syncVisibility()
    }
    private func syncVisibility() {
      let visible = !renderingSuspended && isVisibleInWindow
      controller?.setVisible(visible)
      if visible {
        syncSublayerFrames()
        controller?.resumeRendering()
        if isFirstResponder { updateBlinkTimer(focused: true) }
        requestRender()
      } else {
        stopMomentum()
        displayLink?.isPaused = true
        updateBlinkTimer(focused: false)
      }
    }
    private func syncSublayerFrames() {
      guard let sublayers = layer.sublayers, !sublayers.isEmpty else { return }
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      for sublayer in sublayers where sublayer.frame != bounds { sublayer.frame = bounds }
      CATransaction.commit()
    }
    private func suspendRendering() {
      renderingSuspended = true
      syncVisibility()
    }
    private func resumeRendering() {
      guard renderingSuspended else { return }
      renderingSuspended = false
      syncVisibility()
    }
    override var canBecomeFirstResponder: Bool { true }
    override var inputAccessoryView: UIView? { accessoryBar }
    override func becomeFirstResponder() -> Bool { updateFocus(super.becomeFirstResponder(), true) }
    override func resignFirstResponder() -> Bool { updateFocus(super.resignFirstResponder(), false) }
    private func updateFocus(_ changed: Bool, _ focused: Bool) -> Bool {
      if changed {
        controller?.setFocused(focused)
        updateBlinkTimer(focused: focused)
        requestRender()
      }
      return changed
    }
    private func dispatchPresses(
      _ presses: Set<UIPress>, _ action: ghostty_input_action_e, when: (UIKey) -> Bool
    ) -> Set<UIPress> {
      presses.filter { press in
        guard let key = press.key, when(key) else { return true }
        send(key, action: action)
        return false
      }
    }
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
      let rest = dispatchPresses(presses, GHOSTTY_ACTION_PRESS) { markedText.isEmpty && encodeDirectly($0) }
      if !rest.isEmpty { super.pressesBegan(rest, with: event) }
    }
    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
      let rest = dispatchPresses(presses, GHOSTTY_ACTION_RELEASE) { heldKeys[$0.keyCode] != nil }
      if !rest.isEmpty { super.pressesEnded(rest, with: event) }
    }
    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) { pressesEnded(presses, with: event) }
    private func encodeDirectly(_ key: UIKey) -> Bool {
      if !key.modifierFlags.isDisjoint(with: [.control, .alternate, .command]) { return true }
      let scalar = key.charactersIgnoringModifiers.unicodeScalars.first?.value ?? 0
      return key.characters.isEmpty || scalar < 0x20 || scalar == 0x7F || (0xF700...0xF8FF).contains(scalar)
    }
    private func send(_ key: UIKey, action: ghostty_input_action_e) {
      guard let controller, unsafe controller.surface != nil, let macCode = HIDKeyCodes.macKeyCode[key.keyCode.rawValue] else { return }
      heldKeys[key.keyCode] = action == GHOSTTY_ACTION_RELEASE ? nil : macCode
      let event = unsafe makeGhosttyKey(
        action: action, keycode: macCode, mods: ghosttyMods(key.modifierFlags),
        consumed: ghosttyMods(key.modifierFlags.subtracting([.control, .command])),
        codepoint: key.charactersIgnoringModifiers.unicodeScalars.first?.value ?? 0)
      let (text, first) = (key.characters, key.characters.unicodeScalars.first?.value ?? 0)
      let printable = action != GHOSTTY_ACTION_RELEASE && !text.isEmpty && first >= 0x20 && first != 0x7F && !(0xF700...0xF8FF).contains(first)
      unsafe controller.sendKey(event, text: printable ? text : nil)
    }
    private func accessoryKey(_ key: TerminalAccessoryBar.Key) {
      switch key {
      case .special(let special): controller?.press(special, modifiers: accessoryBar.takeModifiers())
      case .text(let text): sendText(text, modifiers: accessoryBar.takeModifiers())
      case .paste: controller?.perform("paste_from_clipboard")
      case .dismissKeyboard: _ = resignFirstResponder()
      }
    }
    private func sendText(_ text: String, modifiers: TerminalModifiers) {
      guard let controller else { return }
      if !modifiers.isDisjoint(with: [.control, .option]), let code = Self.letterKeyCode(text) {
        controller.pressKey(code: code, codepoint: text.unicodeScalars.first?.value ?? 0, modifiers: modifiers)
      } else if modifiers.contains(.option), !text.isEmpty {
        controller.type("\u{1B}\(text)")
      } else { controller.type(text) }
    }
    static func letterKeyCode(_ text: String) -> UInt32? {
      guard text.count == 1, let scalar = text.lowercased().unicodeScalars.first,
        (UInt32(UInt8(ascii: "a"))...UInt32(UInt8(ascii: "z"))).contains(scalar.value) else { return nil }
      return HIDKeyCodes.macKeyCode[0x04 + Int(scalar.value - UInt32(UInt8(ascii: "a")))]
    }
    var hasText: Bool { true }
    func insertText(_ text: String) {
      markedSelection = NSRange(location: 0, length: 0)
      if !markedText.isEmpty {
        markedText = ""
        syncPreedit()
      }
      let mods = accessoryBar.takeModifiers()
      if text == "\n" { controller?.press(.enter, modifiers: mods) } else { sendText(text, modifiers: mods) }
    }
    func deleteBackward() { controller?.press(.backspace, modifiers: accessoryBar.takeModifiers()) }
    func setPointerShape(_ shape: ghostty_action_mouse_shape_e) {}
    func ringBell() { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    private func makeDisplayLink(_ selector: Selector) -> CADisplayLink {
      let link = CADisplayLink(target: self, selector: selector)
      link.preferredFrameRateRange = DisplayCadence.interactive
      link.add(to: .main, forMode: .common)
      return link
    }
    // iOS uses Ghostty's external drain mode: coalesce GHOSTTY_ACTION_RENDER on a display link.
    @discardableResult
    func requestRender() -> Bool {
      renderPending = true
      guard isVisibleInWindow, !renderingSuspended else { return true }
      displayLink = displayLink ?? makeDisplayLink(#selector(displayTick(_:)))
      displayLink?.isPaused = false
      return true
    }
    @objc private func displayTick(_ link: CADisplayLink) {
      guard !renderingSuspended, isVisibleInWindow, renderPending else {
        link.isPaused = true
        return
      }
      renderPending = false
      controller?.renderNow()
    }
    private func updateBlinkTimer(focused: Bool) {
      blinkTimer?.invalidate()
      blinkTimer = nil
      guard focused, isVisibleInWindow, !renderingSuspended else { return }
      let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in MainActor.assumeIsolated { _ = self?.requestRender() } }
      RunLoop.main.add(timer, forMode: .common)
      blinkTimer = timer
    }
    func stopRendering() {
      stopMomentum()
      displayLink?.invalidate()
      blinkTimer?.invalidate()
      (displayLink, blinkTimer, renderPending) = (nil, nil, false)
    }
  }
  extension TerminalSurfaceUIView: UITextInput {
    private func offsetOf(_ pos: UITextPosition) -> Int { (pos as? TerminalTextPosition)?.offset ?? 0 }
    var selectedTextRange: UITextRange? {
      get { TerminalTextRange(markedSelection.location, NSMaxRange(markedSelection)) }
      set {
        guard let range = newValue as? TerminalTextRange else { return }
        let count = markedText.utf16.count
        let lower = min(max(0, range.lower), count)
        let upper = min(max(lower, range.upper), count)
        markedSelection = NSRange(location: lower, length: upper - lower)
      }
    }
    var markedTextRange: UITextRange? { markedText.isEmpty ? nil : TerminalTextRange(0, markedText.utf16.count) }
    func setMarkedText(_ markedText: String?, selectedRange: NSRange) {
      let text = markedText ?? ""
      let count = text.utf16.count
      let rawLocation = selectedRange.location == NSNotFound ? count : selectedRange.location
      let location = min(max(0, rawLocation), count)
      let length = min(max(0, selectedRange.length), count - location)
      (self.markedText, markedSelection) = (text, NSRange(location: location, length: length))
      syncPreedit()
    }
    func unmarkText() {
      markedSelection = NSRange(location: 0, length: 0)
      guard !markedText.isEmpty else { return }
      let committed = markedText
      markedText = ""
      syncPreedit()
      controller?.type(committed)
    }
    func syncPreedit() { controller?.setPreedit(markedText.isEmpty ? nil : markedText) }
    var beginningOfDocument: UITextPosition { TerminalTextPosition(0) }
    var endOfDocument: UITextPosition { TerminalTextPosition(markedText.utf16.count) }
    func text(in range: UITextRange) -> String? {
      guard let range = range as? TerminalTextRange else { return nil }
      let utf16 = Array(markedText.utf16)
      let lower = max(0, min(range.lower, utf16.count))
      return String(decoding: utf16[lower..<max(lower, min(range.upper, utf16.count))], as: UTF16.self)
    }
    func replace(_ range: UITextRange, withText text: String) { insertText(text) }
    func textRange(from fromPos: UITextPosition, to toPos: UITextPosition) -> UITextRange? {
      guard let from = fromPos as? TerminalTextPosition, let to = toPos as? TerminalTextPosition else { return nil }
      return TerminalTextRange(min(from.offset, to.offset), max(from.offset, to.offset))
    }
    func position(from position: UITextPosition, offset: Int) -> UITextPosition? {
      guard let pos = position as? TerminalTextPosition else { return nil }
      let (target, overflow) = pos.offset.addingReportingOverflow(offset)
      guard !overflow, (0...markedText.utf16.count).contains(target) else { return nil }
      return TerminalTextPosition(target)
    }
    func position(from position: UITextPosition, in direction: UITextLayoutDirection, offset: Int) -> UITextPosition? {
      let delta: Int
      if direction == .left || direction == .up {
        let (negated, overflow) = 0.subtractingReportingOverflow(offset)
        guard !overflow else { return nil }
        delta = negated
      } else { delta = offset }
      return self.position(from: position, offset: delta)
    }
    func compare(_ position: UITextPosition, to other: UITextPosition) -> ComparisonResult {
      let (lhs, rhs) = (offsetOf(position), offsetOf(other))
      return lhs < rhs ? .orderedAscending : (lhs > rhs ? .orderedDescending : .orderedSame)
    }
    func offset(from: UITextPosition, to toPosition: UITextPosition) -> Int { offsetOf(toPosition) - offsetOf(from) }
    func position(within range: UITextRange, farthestIn direction: UITextLayoutDirection) -> UITextPosition? {
      direction == .left || direction == .up ? range.start : range.end
    }
    func characterRange(byExtending position: UITextPosition, in direction: UITextLayoutDirection) -> UITextRange? {
      self.position(from: position, in: direction, offset: 1).flatMap { textRange(from: position, to: $0) }
    }
    func baseWritingDirection(for position: UITextPosition, in direction: UITextStorageDirection) -> NSWritingDirection { .leftToRight }
    func setBaseWritingDirection(_ writingDirection: NSWritingDirection, for range: UITextRange) {}
    func firstRect(for range: UITextRange) -> CGRect { caretRect(for: range.start) }
    func caretRect(for position: UITextPosition) -> CGRect {
      guard let rect = controller?.imePoint() else { return .zero }
      return CGRect(x: rect.minX, y: rect.minY - rect.height, width: max(rect.width, 1), height: max(rect.height, 1))
    }
    func selectionRects(for range: UITextRange) -> [UITextSelectionRect] { [] }
    func closestPosition(to point: CGPoint) -> UITextPosition? { endOfDocument }
    func closestPosition(to point: CGPoint, within range: UITextRange) -> UITextPosition? { range.end }
    func characterRange(at point: CGPoint) -> UITextRange? { nil }
  }
  extension TerminalSurfaceUIView: UIEditMenuInteractionDelegate, UIGestureRecognizerDelegate {
    private func mouseButton(_ surf: ghostty_surface_t, _ pressed: Bool, mods: ghostty_input_mods_e) {
      unsafe ghostty_surface_mouse_button(surf, pressed ? GHOSTTY_MOUSE_PRESS : GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_LEFT, mods)
    }
    @objc func tapped(_ recognizer: UITapGestureRecognizer) {
      if !isFirstResponder { _ = becomeFirstResponder() }
      guard let surf = unsafe controller?.surface else { return }
      let hasSelection = unsafe ghostty_surface_has_selection(surf)
      if selecting || hasSelection {
        unsafe ghostty_surface_clear_selection(surf)
        selecting = false
        return
      }
      guard unsafe ghostty_surface_mouse_captured(surf) else { return }
      let point = recognizer.location(in: self)
      unsafe ghostty_surface_mouse_pos(surf, point.x, point.y, GHOSTTY_MODS_NONE)
      unsafe mouseButton(surf, true, mods: GHOSTTY_MODS_NONE)
      unsafe mouseButton(surf, false, mods: GHOSTTY_MODS_NONE)
    }
    @objc func panned(_ recognizer: UIPanGestureRecognizer) {
      switch recognizer.state {
      case .began:
        stopMomentum()
        lastPan = .zero
      case .changed:
        let delta = recognizer.translation(in: self)
        scroll(deltaX: delta.x - lastPan.x, deltaY: delta.y - lastPan.y, momentum: false)
        lastPan = delta
      case .ended: startMomentum(velocity: recognizer.velocity(in: self).y)
      default: break
      }
    }
    func scroll(deltaX: CGFloat, deltaY: CGFloat, momentum: Bool) {
      guard let controller, let surf = unsafe controller.surface else { return }
      if controller.smoothScroll(deltaPointsY: deltaY, scale: traitCollection.displayScale) { return }
      let mods: Int32 = 1 | (momentum ? Int32(GHOSTTY_MOUSE_MOMENTUM_CHANGED.rawValue) << 1 : 0)
      unsafe ghostty_surface_mouse_scroll(surf, Double(deltaX), Double(deltaY), mods)
    }
    func startMomentum(velocity: CGFloat) {
      stopMomentum()
      guard window != nil, !renderingSuspended else { return }
      coast = TerminalMomentum(velocity: velocity)
      if !coast.isFinished { momentum = makeDisplayLink(#selector(momentumStep(_:))) }
    }
    func stopMomentum() {
      momentum?.invalidate()
      (momentum, coast) = (nil, TerminalMomentum(velocity: 0))
    }
    @objc func momentumStep(_ link: CADisplayLink) {
      let distance = coast.step(timestamp: link.timestamp, target: link.targetTimestamp)
      if distance != 0 { scroll(deltaX: 0, deltaY: distance, momentum: true) }
      if coast.isFinished { stopMomentum() }
    }
    @objc func longPressed(_ recognizer: UILongPressGestureRecognizer) {
      guard let surf = unsafe controller?.surface else { return }
      let (point, shift) = (recognizer.location(in: self), GHOSTTY_MODS_SHIFT)
      switch recognizer.state {
      case .began:
        selecting = true
        unsafe ghostty_surface_mouse_pos(surf, point.x, point.y, shift)
        unsafe mouseButton(surf, true, mods: shift)
      case .changed: unsafe ghostty_surface_mouse_pos(surf, point.x, point.y, shift)
      case .ended, .cancelled:
        unsafe mouseButton(surf, false, mods: shift)
        editMenu.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: point))
      default: break
      }
    }
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { false }
    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
      switch action {
      case #selector(copy(_:)): controller?.hasSelection ?? false
      case #selector(paste(_:)): UIPasteboard.general.hasStrings
      case #selector(selectAll(_:)): true
      default: false
      }
    }
    override func copy(_ sender: Any?) { controller?.copy() }
    override func paste(_ sender: Any?) { controller?.perform("paste_from_clipboard") }
    override func selectAll(_ sender: Any?) { controller?.selectAll() }
  }
  final class TerminalAccessoryBar: UIInputView {
    enum Key: Equatable { case special(TerminalKey), text(String), paste, dismissKeyboard }
    var onKey: ((Key) -> Void)?
    private var modifiers: TerminalModifiers = []
    private var toggles: [TerminalModifiers: UIButton] = [:]
    init(frame: CGRect) {
      super.init(frame: frame, inputViewStyle: .keyboard)
      allowsSelfSizing = true
      let (scroll, stack) = (UIScrollView(), UIStackView())
      (scroll.showsHorizontalScrollIndicator, scroll.translatesAutoresizingMaskIntoConstraints) = (false, false)
      (stack.axis, stack.spacing, stack.translatesAutoresizingMaskIntoConstraints) = (.horizontal, 6, false)
      addSubview(scroll)
      scroll.addSubview(stack)
      let guide = scroll.contentLayoutGuide
      NSLayoutConstraint.activate([
        scroll.leadingAnchor.constraint(equalTo: leadingAnchor), scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
        scroll.topAnchor.constraint(equalTo: topAnchor), scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
        heightAnchor.constraint(equalToConstant: 46), stack.heightAnchor.constraint(equalToConstant: 34),
        stack.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 8),
        stack.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -8),
        stack.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
      ])
      let nav: [(String, TerminalKey)] = [("Left", .arrowLeft), ("Down", .arrowDown), ("Up", .arrowUp), ("Right", .arrowRight)]
      let items: [UIButton] =
        [makeKey("Escape", .special(.escape), title: "esc"), makeToggle(.control, title: "ctrl", label: "Control"),
         makeToggle(.option, title: "alt", label: "Option"), makeKey("Tab", .special(.tab), title: "tab")]
        + nav.map { makeKey($0.0, .special($0.1), symbol: "arrow.\($0.0.lowercased())") }
        + ["~", "|", "/", "-", "`"].map { makeKey($0, .text($0), title: $0) }
        + [makeKey("Paste", .paste, symbol: "doc.on.clipboard"),
           makeKey("Hide keyboard", .dismissKeyboard, symbol: "keyboard.chevron.compact.down")]
      for item in items { stack.addArrangedSubview(item) }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    func takeModifiers() -> TerminalModifiers {
      let current = modifiers
      for flag: TerminalModifiers in [.control, .option] where current.contains(flag) { setToggle(flag, isOn: false) }
      return current
    }
    private func setToggle(_ flag: TerminalModifiers, isOn: Bool) {
      if isOn { modifiers.insert(flag) } else { modifiers.remove(flag) }
      guard let button = toggles[flag] else { return }
      var config: UIButton.Configuration = isOn ? .filled() : .gray()
      config.title = button.configuration?.title
      (button.configuration, button.accessibilityValue) = (config, isOn ? "On" : "Off")
    }
    private func makeToggle(_ flag: TerminalModifiers, title: String, label: String) -> UIButton {
      var config = UIButton.Configuration.gray()
      config.title = title
      let button = UIButton(
        configuration: config,
        primaryAction: UIAction { [weak self] _ in if let self { self.setToggle(flag, isOn: !self.modifiers.contains(flag)) } })
      (button.accessibilityLabel, button.accessibilityValue) = (label, "Off")
      button.accessibilityTraits.insert(.button)
      toggles[flag] = button
      return button
    }
    private func makeKey(_ label: String, _ key: Key, title: String? = nil, symbol: String? = nil) -> UIButton {
      var config = UIButton.Configuration.gray()
      (config.title, config.image, config.contentInsets) = (
        title, symbol.flatMap { UIImage(systemName: $0) }, NSDirectionalEdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 10)
      )
      let button = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in self?.onKey?(key) })
      button.accessibilityLabel = label
      return button
    }
  }
  final class TerminalTextPosition: UITextPosition {
    let offset: Int
    init(_ offset: Int) { self.offset = offset }
  }
  final class TerminalTextRange: UITextRange {
    let lower, upper: Int
    init(_ lower: Int, _ upper: Int) { (self.lower, self.upper) = (lower, upper) }
    override var start: UITextPosition { TerminalTextPosition(lower) }
    override var end: UITextPosition { TerminalTextPosition(upper) }
    override var isEmpty: Bool { lower == upper }
  }
  func ghosttyMods(_ flags: UIKeyModifierFlags) -> ghostty_input_mods_e {
    ghostty_input_mods_e(
      rawValue: packGhosttyMods(flags, [
        (.shift, GHOSTTY_MODS_SHIFT), (.control, GHOSTTY_MODS_CTRL), (.alternate, GHOSTTY_MODS_ALT),
        (.command, GHOSTTY_MODS_SUPER), (.alphaShift, GHOSTTY_MODS_CAPS),
      ]))
  }
#endif
