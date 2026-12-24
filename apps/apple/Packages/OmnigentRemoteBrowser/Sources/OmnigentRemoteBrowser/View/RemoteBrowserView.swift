import AVFoundation
import ImageIO
import Observation
import OmnigentCoreFFI
import QuartzCore
import os

#if os(macOS)
  public import AppKit
  public import OmnigentInput
  /// The platform view type.
  public typealias RemotePlatformView = NSView
#else
  public import UIKit
  /// The platform view type.
  public typealias RemotePlatformView = UIView
#endif

/// Shows a remote tab: hardware-decoded video in an `AVSampleBufferDisplayLayer`, letterboxed
/// and scaled to fit (then zoomed and panned locally on iOS), a JPEG still until the first
/// frame, the page's cursor, and a scroll indicator for mobile pages; input goes to the store in
/// viewport CSS pixels. Input handling is in the platform extensions.
public final class RemoteBrowserView: RemotePlatformView {
  /// The tab.
  public let store: RemoteBrowserStore
  let renderer = RemoteVideoRenderer()
  private let stillLayer = CALayer()
  private let indicatorLayer = CALayer()
  private var showsVideo = false
  private var lastStill: StillImage?
  private var lastScroll: RemoteScrollMetrics?
  private var indicatorFade: Task<Void, Never>?
  private var lastViewport: RemoteViewport?
  private var zoomResets = 0
  /// Local zoom and pan (design doc section 16.3); identity on macOS.
  var zoom = RemoteZoomState()
  /// The rubber-band displacement at the page's edges, view points.
  var rubberBand = CGPoint.zero
  #if os(iOS)
    var touchInput: RemoteTouchController?
    let keyboardProxy = RemoteKeyboardProxy()
    /// When the user last tapped the page; a field focused soon after shows the keyboard.
    var lastTapAt: ContinuousClock.Instant?
    /// When the keyboard was last hidden because the page's field lost focus.
    var keyboardHiddenAt: ContinuousClock.Instant?
    var keyboardHide: Task<Void, Never>?
  #endif
  #if os(macOS)
    var trackingArea: NSTrackingArea?
    var pointerInside = false
    let textComposer = TextInputComposer()
  #endif

  /// Creates the view and connects it to the store's video.
  /// - Parameter store: The tab.
  public init(store: RemoteBrowserStore) {
    self.store = store
    super.init(frame: CGRect(x: 0, y: 0, width: 800, height: 500))
    #if os(macOS)
      wantsLayer = true
      layer?.masksToBounds = true
      layer?.addSublayer(stillLayer)
      layer?.addSublayer(renderer.layer)
      textComposer.sink = self
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
      setAccessibilityLabel("Remote page")
      setAccessibilityIdentifier("remote-browser.surface")
    #else
      isAccessibilityElement = true
      accessibilityLabel = "Remote page"
      accessibilityIdentifier = "remote-browser.surface"
      clipsToBounds = true
      layer.addSublayer(stillLayer)
      layer.addSublayer(renderer.layer)
      layer.addSublayer(indicatorLayer)
      installGestures()
    #endif
    indicatorLayer.backgroundColor = CGColor(gray: 0.35, alpha: 0.6)
    indicatorLayer.cornerRadius = RemoteScrollIndicator.width / 2
    indicatorLayer.opacity = 0
    stillLayer.contentsGravity = .resize
    renderer.showPicture = { [weak self] image, resized in
      guard let self else { return }
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      stillLayer.contents = image
      if resized { relayout() }
      CATransaction.commit()
    }
    renderer.videoSizeChanged = { [weak self] _ in self?.relayout() }
    renderer.keyframeEnqueued = { [weak self] in
      guard let self, !self.showsVideo, self.store.snapshot.settings?.codec != .jpeg else { return }
      self.showsVideo = true
      self.relayout()
    }
    store.renderer = renderer
    updateStill()
    observeStore()
    relayout()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    nil
  }

  /// The current fit of the viewport in the view, once its size is known.
  public var geometry: RemoteViewportGeometry? {
    let viewport =
      store.isChrome
      ? store.picture?.viewport
      : store.snapshot.viewport
        ?? renderer.videoSize.map { RemoteViewportGeometry.viewport(videoSize: $0) }
    guard var fit = viewport.flatMap({ RemoteViewportGeometry(viewport: $0, bounds: bounds.size) })
    else { return nil }
    // Where the remote follows the view, a size mismatch is a resize in flight: keep the page
    // at the top left, where it lands, instead of centring it for a moment.
    if store.viewportMode.followsView && !store.isChrome { fit.contentRect.origin = .zero }
    return fit
  }

  /// The fit with the local zoom applied: where the page is drawn and how touches map to it.
  public var displayGeometry: RemoteViewportGeometry? {
    geometry.map { zoom.apply(to: $0) }
  }

  #if os(macOS)
    override public var isFlipped: Bool { true }

    override public func layout() {
      super.layout()
      relayout()
    }
  #else
    override public func layoutSubviews() {
      super.layoutSubviews()
      relayout()
    }
  #endif

  func relayout(animated: Bool = false) {
    if let fit = geometry {
      // A new remote size starts unzoomed; otherwise the zoom stays inside the view.
      if lastViewport != fit.viewport {
        lastViewport = fit.viewport
        zoom = RemoteZoomState()
      }
      zoom.clamp(fit: fit.contentRect, bounds: bounds.size)
    }
    CATransaction.begin()
    CATransaction.setDisableActions(!animated)
    if animated { CATransaction.setAnimationDuration(0.25) }
    let band = rubberBand.x.isFinite && rubberBand.y.isFinite ? rubberBand : .zero
    let rect = (displayGeometry?.contentRect ?? bounds).offsetBy(dx: band.x, dy: band.y)
    renderer.layer.frame = rect
    stillLayer.frame = rect
    stillLayer.isHidden = showsVideo
    renderer.layer.isHidden = !showsVideo
    updateIndicator(content: rect)
    CATransaction.commit()
    cursorChanged()
    reportSize()
    updateAccessibilityValue()
  }

  /// The page title, and the zoom when zoomed, for VoiceOver (and UI tests).
  private func updateAccessibilityValue() {
    var value = store.navigation.title
    let percent = zoom.isZoomed ? Int((zoom.scale * 100).rounded()) : nil
    if let percent { value += ", zoomed \(percent)%" }
    if store.zoomPercent != percent { store.zoomPercent = percent }
    #if os(macOS)
      setAccessibilityValue(value)
    #else
      accessibilityValue = value
    #endif
  }

  /// Tells the store the view's size, for the viewport modes that follow it.
  private func reportSize() {
    #if os(macOS)
      let scale = hostWindowScale
    #else
      let scale = traitCollection.displayScale
    #endif
    store.viewChanged(size: bounds.size, scale: scale)
  }

  /// The mobile page's scroll indicator (its own overlay scroll bars are hidden).
  private func updateIndicator(content: CGRect) {
    guard store.viewportMode.isMobile, let metrics = store.snapshot.scroll,
      let indicator = RemoteScrollIndicator(metrics: metrics, content: content)
    else {
      indicatorLayer.opacity = 0
      return
    }
    indicatorLayer.frame = indicator.thumb
  }

  /// The scroll indicator for the current metrics, when the page scrolls.
  var scrollIndicator: RemoteScrollIndicator? {
    guard let metrics = store.snapshot.scroll, let rect = displayGeometry?.contentRect else {
      return nil
    }
    return RemoteScrollIndicator(metrics: metrics, content: rect)
  }

  /// Shows the scroll indicator while the page scrolls, then fades it.
  func flashIndicator() {
    guard store.viewportMode.isMobile, scrollIndicator != nil else { return }
    indicatorLayer.opacity = 1
    indicatorFade?.cancel()
    indicatorFade = Task { [weak self] in
      do {
        try await Task.sleep(for: .seconds(1.2))
      } catch {
        return  // Scrolled again.
      }
      self?.indicatorLayer.opacity = 0
    }
  }

  private func observeStore() {
    withObservationTracking {
      _ = store.snapshot.viewport
      _ = store.snapshot.nav
      _ = store.snapshot.cursor
      _ = store.snapshot.scroll
      _ = store.snapshot.textInput
      _ = store.viewportMode
      _ = store.still
      _ = store.zoomResets
    } onChange: { [weak self] in
      Task { @MainActor in
        guard let self else { return }
        if self.store.zoomResets != self.zoomResets {
          self.zoomResets = self.store.zoomResets
          self.zoom = RemoteZoomState()
          self.relayout(animated: true)
        }
        let scrolled = self.store.snapshot.scroll != self.lastScroll
        self.lastScroll = self.store.snapshot.scroll
        self.updateStill()
        self.relayout()
        if scrolled { self.flashIndicator() }
        #if os(iOS)
          self.textInputChanged()
        #endif
        self.observeStore()
      }
    }
  }

  private func updateStill() {
    guard let still = store.still, still != lastStill else { return }
    lastStill = still
    let jpeg = still.jpeg
    guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
      let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
    else {
      Self.log.error("A remote still (\(jpeg.count) bytes) is not a decodable JPEG.")
      return
    }
    stillLayer.contents = image
    if still.kind == .still, store.snapshot.settings?.codec == .jpeg { showsVideo = false }
  }

  private static let log = Logger(subsystem: "ai.omnigent.remote-browser", category: "view")
}

#if os(macOS)
  /// macOS input: the shared `InputTranslator` for mouse, trackpad and keys, the shared
  /// `TextInputComposer` for IME, mapped to the remote viewport by `RemoteInputMapping`.
  extension RemoteBrowserView {
    override public var acceptsFirstResponder: Bool { true }

    override public func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override public func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let trackingArea { removeTrackingArea(trackingArea) }
      let area = NSTrackingArea(
        rect: .zero,
        options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
        owner: self)
      addTrackingArea(area)
      trackingArea = area
    }

    // MARK: Mouse

    private func forwardMouse(_ event: NSEvent) {
      let location = convert(event.locationInWindow, from: nil)
      guard let geometry,
        let pointer = InputTranslator.pointerInput(for: event, location: location)
      else { return }
      guard let input = RemoteInputMapping.mouse(pointer, geometry: geometry) else {
        // Over the letterbox: the page sees the pointer leave once.
        if pointerInside, pointer.kind == .move {
          pointerInside = false
          var leave = pointer
          leave.kind = .leave
          RemoteInputMapping.mouse(leave, geometry: geometry).map(store.send)
        }
        return
      }
      pointerInside = input.kind != .leave
      store.send(input)
    }

    override public func mouseDown(with event: NSEvent) {
      hostWindow?.makeFirstResponder(self)
      forwardMouse(event)
    }

    override public func rightMouseDown(with event: NSEvent) {
      hostWindow?.makeFirstResponder(self)
      forwardMouse(event)
    }

    override public func mouseUp(with event: NSEvent) { forwardMouse(event) }
    override public func mouseDragged(with event: NSEvent) { forwardMouse(event) }
    override public func mouseMoved(with event: NSEvent) { forwardMouse(event) }
    override public func mouseEntered(with event: NSEvent) { forwardMouse(event) }
    override public func mouseExited(with event: NSEvent) { forwardMouse(event) }
    override public func rightMouseUp(with event: NSEvent) { forwardMouse(event) }
    override public func rightMouseDragged(with event: NSEvent) { forwardMouse(event) }
    override public func otherMouseDown(with event: NSEvent) { forwardMouse(event) }
    override public func otherMouseUp(with event: NSEvent) { forwardMouse(event) }
    override public func otherMouseDragged(with event: NSEvent) { forwardMouse(event) }
    override public func scrollWheel(with event: NSEvent) { forwardMouse(event) }

    // MARK: Keyboard

    override public func keyDown(with event: NSEvent) {
      guard !event.modifierFlags.contains(.command) else {
        forwardKeyEvent(event)
        return
      }
      textComposer.keyDown(event, context: inputContext)
    }

    override public func keyUp(with event: NSEvent) {
      sendKeys(event)
    }

    override public func flagsChanged(with event: NSEvent) {
      sendKeys(event)
    }

    /// Editing chords go to the page while it has focus; other shortcuts stay with the app,
    /// since the remote page cannot hand back keys it did not handle. With a v1.1 host they
    /// become edit commands that use this Mac's pasteboard (a Linux page would read ⌘C as
    /// Meta+C, and a macOS runner would copy to its own pasteboard).
    override public func performKeyEquivalent(with event: NSEvent) -> Bool {
      guard event.type == .keyDown, hostWindow?.firstResponder === self, store.canSendInput,
        event.modifierFlags.intersection([.command, .control, .option]) == .command,
        let key = event.charactersIgnoringModifiers?.lowercased(),
        Self.pageEditingKeys.contains(key)
      else { return super.performKeyEquivalent(with: event) }
      if store.isChrome && key == "v" {
        store.paste()
        return true
      }
      guard store.canEdit else {
        forwardKeyEvent(event)
        return true
      }
      switch key {
      case "c": store.copy()
      case "x": store.cut()
      case "v": store.paste()
      case "a": store.selectAll()
      default: store.edit(event.modifierFlags.contains(.shift) ? .redo : .undo)
      }
      return true
    }

    /// The window's backing scale.
    var hostWindowScale: Double { hostWindow.map { Double($0.backingScaleFactor) } ?? 1 }

    private static let pageEditingKeys: Set<String> = ["a", "c", "v", "x", "z"]

    private func sendKeys(_ event: NSEvent) {
      let inputs = InputTranslator.keyInputs(for: event)
      let characters = event.type == .flagsChanged ? "" : (event.characters ?? "")
      for key in RemoteInputMapping.keys(inputs, characters: characters) {
        store.send(key)
      }
    }

    // MARK: Cursor

    override public func resetCursorRects() {
      guard let geometry else { return }
      addCursorRect(geometry.contentRect, cursor: currentCursor)
    }

    func cursorChanged() {
      guard let window = hostWindow else { return }
      window.invalidateCursorRects(for: self)
      let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
      if geometry?.contentRect.contains(point) == true { currentCursor.set() }
    }

    private var currentCursor: NSCursor {
      if let custom = store.snapshot.cursor.custom, let image = NSImage(data: custom.png) {
        let factor = (geometry?.scale ?? 1) / max(custom.scale, 1)
        image.size = NSSize(width: image.size.width * factor, height: image.size.height * factor)
        return NSCursor(
          image: image,
          hotSpot: NSPoint(x: custom.hotspotX * factor, y: custom.hotspotY * factor))
      }
      return store.snapshot.cursor.pageCursor.nsCursor
    }

    /// `NSView.window` is `unowned(unsafe)`; AppKit keeps it valid while the view is in a
    /// window, and this view only reads it on the main thread during its own callbacks.
    var hostWindow: NSWindow? { unsafe window }
  }

  // MARK: IME

  extension RemoteBrowserView: TextInputSink {
    /// Sends a plain key.
    public func forwardKeyEvent(_ event: NSEvent) {
      sendKeys(event)
    }

    /// Sends committed text.
    public func commitText(_ text: String, replacementRange: NSRange) {
      store.send(
        ImeInput(
          op: .commit, text: text, selection: nil, replacement: ImeRange(replacementRange)))
    }

    /// Sends marked text.
    public func setComposition(_ text: String, selectedRange: NSRange, replacementRange: NSRange) {
      store.send(
        ImeInput(
          op: .setComposition, text: text, selection: ImeRange(selectedRange),
          replacement: ImeRange(replacementRange)))
    }

    /// Commits the composition.
    public func finishComposing(keepSelection: Bool) {
      store.send(ImeInput(op: .finish, text: nil, selection: nil, replacement: nil))
    }

    /// Drops the composition.
    public func cancelComposition() {
      store.send(ImeInput(op: .cancel, text: nil, selection: nil, replacement: nil))
    }
  }

  extension RemoteBrowserView: NSTextInputClient {
    /// `NSTextInputClient`: inserted text.
    public func insertText(_ string: Any, replacementRange: NSRange) {
      textComposer.insertText(string, replacementRange: replacementRange)
    }

    /// `NSTextInputClient`: marked text.
    public func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
      textComposer.setMarkedText(
        string, selectedRange: selectedRange, replacementRange: replacementRange)
    }

    /// `NSTextInputClient`: commit marked text.
    public func unmarkText() {
      textComposer.unmarkText()
    }

    /// `NSTextInputClient`: whether text is marked.
    public func hasMarkedText() -> Bool {
      textComposer.hasMarkedText
    }

    /// `NSTextInputClient`: the marked range.
    public func markedRange() -> NSRange {
      textComposer.markedRange
    }

    /// `NSTextInputClient`: no selection is mirrored from the page.
    public func selectedRange() -> NSRange {
      NSRange(location: NSNotFound, length: 0)
    }

    /// `NSTextInputClient`: underline and background.
    public func validAttributesForMarkedText() -> [NSAttributedString.Key] {
      TextInputComposer.validAttributesForMarkedText
    }

    /// `NSTextInputClient`: page text is not mirrored.
    public func attributedSubstring(
      forProposedRange range: NSRange, actualRange: NSRangePointer?
    ) -> NSAttributedString? {
      // The remote page's text is not mirrored here.
      nil
    }

    /// `NSTextInputClient`: not available for a remote page.
    public func characterIndex(for point: NSPoint) -> Int {
      NSNotFound
    }

    /// Places the input method at the visible remote caret, accounting for the letterbox.
    public func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?)
      -> NSRect
    {
      guard let window = hostWindow else { return .zero }
      let rect = geometry?.contentRect ?? bounds
      var local = CGRect(x: rect.minX, y: rect.maxY, width: 0, height: 0)
      if let geometry, let caret = store.snapshot.textInput.caret,
        caret.x.isFinite, caret.y.isFinite, caret.width.isFinite, caret.height.isFinite,
        caret.width >= 0, caret.height >= 0
      {
        let origin = geometry.viewPoint(for: CGPoint(x: caret.x, y: caret.y))
        let visible = CGRect(
          origin: origin,
          size: CGSize(width: caret.width * geometry.scale, height: caret.height * geometry.scale)
        ).intersection(rect)
        if !visible.isNull { local = visible }
      }
      return window.convertToScreen(convert(local, to: nil))
    }

    override public func doCommand(by selector: Selector) {
      // Editing commands reach the page as the key events `keyDown` forwards.
    }
  }
#endif

#if os(iOS)
  /// iOS input: touch gestures (`RemoteTouchController`), pointer hover, the software keyboard
  /// (`RemoteKeyboardProxy`) while a remote field has focus, hardware keys, and the edit
  /// actions (Copy, Cut, Paste, Select All from the edit menu or ⌘ shortcuts), which use this
  /// device's pasteboard.
  extension RemoteBrowserView {
    func installGestures() {
      touchInput = RemoteTouchController(view: self)
      keyboardProxy.owner = self
      keyboardProxy.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
      addSubview(keyboardProxy)
    }

    override public var canBecomeFirstResponder: Bool { true }

    func cursorChanged() {}

    // MARK: Software keyboard

    /// The Chrome runner doesn't send field-focus messages.
    func toggleChromeKeyboard() {
      guard store.isChrome, store.canSendInput else { return }
      if keyboardProxy.isFirstResponder {
        keyboardProxy.resignFirstResponder()
      } else {
        let toolbar = UIToolbar()
        toolbar.items = [
          .flexibleSpace(),
          UIBarButtonItem(
            systemItem: .done,
            primaryAction: UIAction { [weak self] _ in
              self?.keyboardProxy.resignFirstResponder()
            }),
        ]
        toolbar.sizeToFit()
        keyboardProxy.inputAccessoryView = toolbar
        keyboardProxy.becomeFirstResponder()
      }
    }

    /// Shows the keyboard when the page focuses an editable field right after the user tapped
    /// it, and hides it when the field loses focus.
    func textInputChanged() {
      if store.isChrome {
        if !store.canSendInput { keyboardProxy.resignFirstResponder() }
        return
      }
      let mode = store.snapshot.textInput.mode
      guard mode != .none, store.canSendInput else {
        keyboardProxy.cancelComposition()
        hideKeyboardIfStillUnfocused()
        return
      }
      keyboardHide?.cancel()
      keyboardHide = nil
      if keyboardProxy.configure(for: mode), keyboardProxy.isFirstResponder {
        keyboardProxy.reloadInputViews()
      }
      // Focus that returns soon after an automatic hide (a resize can blur and refocus the
      // field) brings the keyboard back too.
      let recent = [lastTapAt, keyboardHiddenAt].compactMap { $0 }
        .contains { ContinuousClock.now - $0 < .seconds(2) }
      if recent, !keyboardProxy.isFirstResponder {
        keyboardProxy.becomeFirstResponder()
      }
    }

    /// Hides the keyboard once the page's field has stayed unfocused for 400 ms: in Mobile
    /// Size the keyboard resizes the remote, and Chromium briefly reports no focus meanwhile.
    private func hideKeyboardIfStillUnfocused() {
      guard keyboardProxy.isFirstResponder, keyboardHide == nil else { return }
      keyboardHide = Task { [weak self] in
        do {
          try await Task.sleep(for: .milliseconds(400))
        } catch {
          return  // The field was focused again.
        }
        guard let self else { return }
        self.keyboardHide = nil
        guard self.store.snapshot.textInput.mode == .none, self.keyboardProxy.isFirstResponder
        else { return }
        self.keyboardHiddenAt = .now
        self.becomeFirstResponder()
      }
    }

    /// Types software-keyboard text: Return and Tab as keys, everything else committed as text.
    func typeText(_ text: String) {
      var pending = ""
      func flush() {
        guard !pending.isEmpty else { return }
        store.send(ImeInput(op: .commit, text: pending, selection: nil, replacement: nil))
        pending = ""
      }
      for character in text {
        switch character {
        case "\n", "\r":
          flush()
          pressNamedKey("Enter", hidUsage: 0x28, text: "\r")
        case "\t":
          flush()
          pressNamedKey("Tab", hidUsage: 0x2B)
        default:
          pending.append(character)
        }
      }
      flush()
    }

    /// A key down, its character when it types one, and a key up.
    func pressNamedKey(_ name: String, hidUsage: UInt32, text: String? = nil) {
      let base = KeyInput(
        kind: .rawKeyDown, macKeyCode: nil, hidUsage: hidUsage, code: nil, key: name, text: nil,
        modifiers: 0, repeat: false)
      store.send(base)
      if let text {
        var typed = base
        typed.kind = .char
        typed.text = text
        store.send(typed)
      }
      var release = base
      release.kind = .keyUp
      store.send(release)
    }

    // MARK: Hardware keyboard

    override public func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
      guard sendKeys(presses, down: true) else {
        super.pressesBegan(presses, with: event)
        return
      }
    }

    override public func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
      guard sendKeys(presses, down: false) else {
        super.pressesEnded(presses, with: event)
        return
      }
    }

    /// Sends hardware keys to the page; ⌘ editing chords are left to the edit actions when
    /// the host has them. Returns whether the presses were handled.
    func sendKeys(_ presses: Set<UIPress>, down: Bool) -> Bool {
      guard store.canSendInput else { return false }
      var handled = false
      for press in presses {
        guard let key = press.key else { continue }
        if store.canEdit, key.modifierFlags.contains(.command),
          Self.editChords.contains(key.charactersIgnoringModifiers.lowercased())
        {
          continue
        }
        handled = true
        let usage = UInt32(key.keyCode.rawValue)
        let modifiers = Self.modifiers(key.modifierFlags)
        let name =
          RemoteInputMapping.namedKey(hidUsage: usage)
          ?? (key.characters.isEmpty ? "Unidentified" : key.characters)
        store.send(
          KeyInput(
            kind: down ? .rawKeyDown : .keyUp, macKeyCode: nil, hidUsage: usage, code: nil,
            key: name, text: nil, modifiers: modifiers.rawValue, repeat: false))
        guard down, !key.modifierFlags.contains(.command) else { continue }
        // Return types a carriage return, as on the Mac; other named keys type nothing.
        let text = name == "Enter" ? "\r" : (name == key.characters ? key.characters : "")
        if !text.isEmpty {
          store.send(
            KeyInput(
              kind: .char, macKeyCode: nil, hidUsage: usage, code: nil, key: name, text: text,
              modifiers: modifiers.rawValue, repeat: false))
        }
      }
      return handled
    }

    private static let editChords: Set<String> = ["a", "c", "v", "x", "z"]

    private static func modifiers(_ flags: UIKeyModifierFlags) -> RemoteModifiers {
      var result: RemoteModifiers = []
      if flags.contains(.shift) { result.insert(.shift) }
      if flags.contains(.control) { result.insert(.control) }
      if flags.contains(.alternate) { result.insert(.alt) }
      if flags.contains(.command) { result.insert(.meta) }
      if flags.contains(.alphaShift) { result.insert(.capsLock) }
      return result
    }

    // MARK: Edit actions

    // swiftlint:disable:next discouraged_optional_collection
    override public var keyCommands: [UIKeyCommand]? {  // UIKit's signature.
      guard store.canEdit else { return [] }
      return [
        UIKeyCommand(
          title: "Undo", action: #selector(remoteUndo), input: "z", modifierFlags: .command),
        UIKeyCommand(
          title: "Redo", action: #selector(remoteRedo), input: "z",
          modifierFlags: [.command, .shift]),
      ]
    }

    @objc private func remoteUndo() { store.edit(.undo) }
    @objc private func remoteRedo() { store.edit(.redo) }

    override public func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
      guard store.canEdit else { return super.canPerformAction(action, withSender: sender) }
      let selection = store.snapshot.selection
      let editable = selection?.editable ?? (store.snapshot.textInput.mode != .none)
      let selected = selection.map { !$0.collapsed } ?? true
      switch action {
      case #selector(copy(_:)): return selected
      case #selector(cut(_:)): return selected && editable
      case #selector(paste(_:)): return editable && UIPasteboard.general.hasStrings
      case #selector(selectAll(_:)): return true
      default: return super.canPerformAction(action, withSender: sender)
      }
    }

    override public func copy(_ sender: Any?) { store.copy() }
    override public func cut(_ sender: Any?) { store.cut() }
    override public func paste(_ sender: Any?) { store.paste() }

    override public func selectAll(_ sender: Any?) {
      store.selectAll()
      // Offer Copy (and Cut) for what is now selected.
      touchInput?.presentEditMenuSoon()
    }
  }
#endif
