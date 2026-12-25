import AVFoundation
import ImageIO
import OmnigentCoreFFI
public import OmnigentPlatform
import QuartzCore
import os

#if os(macOS)
  public import AppKit
  public import OmnigentInput
#else
  public import UIKit
#endif
/// The platform view type.
public typealias RemotePlatformView = NativeView
/// Shows a remote tab.
public final class RemoteBrowserView: RemotePlatformView {
  /// The tab.
  public let store: RemoteBrowserStore
  let renderer = RemoteVideoRenderer()
  private let stillLayer = CALayer()
  private let indicatorLayer = CALayer()
  private let observation = NativeObservation()
  private var showsVideo = false
  private var lastStill: StillImage?
  private var lastScroll: RemoteScrollMetrics?
  private var indicatorFade: Task<Void, Never>?
  private var lastViewport: RemoteViewport?
  private var zoomResets = 0
  var zoom = RemoteZoomState()
  var rubberBand = CGPoint.zero
  #if os(iOS)
    var touchInput: RemoteTouchController?
    let keyboardProxy = RemoteKeyboardProxy()
    var lastTapAt: ContinuousClock.Instant?
    var keyboardHiddenAt: ContinuousClock.Instant?
    var keyboardHide: Task<Void, Never>?
  #else
    var trackingArea: NSTrackingArea?
    var pointerInside = false
    let textComposer = TextInputComposer()
  #endif
  /// Creates the view and connects it to the store's video.
  public init(store: RemoteBrowserStore) {
    self.store = store
    super.init(frame: CGRect(x: 0, y: 0, width: 800, height: 500))
    configureAccessibility(
      id: "remote-browser.surface", label: "Remote page", role: .group, isElement: true)
    #if os(macOS)
      wantsLayer = true
      layer?.masksToBounds = true
      for sublayer in [stillLayer, renderer.layer] { layer?.addSublayer(sublayer) }
      textComposer.sink = self
    #else
      clipsToBounds = true
      for sublayer in [stillLayer, renderer.layer, indicatorLayer] { layer.addSublayer(sublayer) }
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
      guard let self, !showsVideo, store.snapshot.settings?.codec != .jpeg else { return }
      showsVideo = true
      relayout()
    }
    store.renderer = renderer
    updateStill()
    observeStore()
    relayout()
  }
  @available(*, unavailable) required init?(coder: NSCoder) { nil }
  /// The current fit of the viewport in the view, once its size is known.
  public var geometry: RemoteViewportGeometry? {
    let viewport = store.isChrome ? store.picture?.viewport : store.snapshot.viewport
        ?? renderer.videoSize.map { RemoteViewportGeometry.viewport(videoSize: $0) }
    guard var fit = viewport.flatMap({ RemoteViewportGeometry(viewport: $0, bounds: bounds.size) })
    else { return nil }
    if store.viewportMode.followsView && !store.isChrome { fit.contentRect.origin = .zero }
    return fit
  }
  /// The fit with the local zoom applied: where the page is drawn and how touches map to it.
  public var displayGeometry: RemoteViewportGeometry? { geometry.map { zoom.apply(to: $0) } }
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
      if lastViewport != fit.viewport { (lastViewport, zoom) = (fit.viewport, RemoteZoomState()) }
      zoom.clamp(fit: fit.contentRect, bounds: bounds.size)
    }
    CATransaction.begin()
    CATransaction.setDisableActions(!animated)
    if animated { CATransaction.setAnimationDuration(0.25) }
    let band = rubberBand.x.isFinite && rubberBand.y.isFinite ? rubberBand : .zero
    let rect = (displayGeometry?.contentRect ?? bounds).offsetBy(dx: band.x, dy: band.y)
    (renderer.layer.frame, stillLayer.frame) = (rect, rect)
    (stillLayer.isHidden, renderer.layer.isHidden) = (showsVideo, !showsVideo)
    updateIndicator(content: rect)
    CATransaction.commit()
    cursorChanged()
    store.viewChanged(size: bounds.size, scale: Double(displayScale))
    var value = store.navigation.title
    let percent = zoom.isZoomed ? Int((zoom.scale * 100).rounded()) : nil
    if let percent { value += ", zoomed \(percent)%" }
    if store.zoomPercent != percent { store.zoomPercent = percent }
    configureAccessibility(value: value)
  }
  private func updateIndicator(content: CGRect) {
    guard store.viewportMode.isMobile, let metrics = store.snapshot.scroll,
      let indicator = RemoteScrollIndicator(metrics: metrics, content: content) else {
      indicatorLayer.opacity = 0
      return
    }
    indicatorLayer.frame = indicator.thumb
  }
  var scrollIndicator: RemoteScrollIndicator? {
    guard let metrics = store.snapshot.scroll, let rect = displayGeometry?.contentRect else {
      return nil
    }
    return RemoteScrollIndicator(metrics: metrics, content: rect)
  }
  func flashIndicator() {
    guard store.viewportMode.isMobile, scrollIndicator != nil else { return }
    indicatorLayer.opacity = 1
    indicatorFade?.cancel()
    indicatorFade = Task { [weak self] in
      guard (try? await Task.sleep(for: .seconds(1.2))) != nil else { return }
      self?.indicatorLayer.opacity = 0
    }
  }
  private func observeStore() {
    observation.observe { [weak self] in
      guard let self else { return }
      _ = (store.snapshot.viewport, store.snapshot.nav, store.snapshot.cursor,
        store.snapshot.scroll, store.snapshot.textInput, store.viewportMode, store.still)
      let resetZoom = store.zoomResets != zoomResets
      if resetZoom { (zoomResets, zoom) = (store.zoomResets, RemoteZoomState()) }
      let scrolled = store.snapshot.scroll != lastScroll
      lastScroll = store.snapshot.scroll
      updateStill()
      relayout(animated: resetZoom)
      if scrolled { flashIndicator() }
      #if os(iOS)
        textInputChanged()
      #endif
    }
  }
  private func updateStill() {
    guard let still = store.still, still != lastStill else { return }
    lastStill = still
    guard let source = CGImageSourceCreateWithData(still.jpeg as CFData, nil),
      let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
      Self.log.error("A remote still (\(still.jpeg.count) bytes) is not a decodable JPEG.")
      return
    }
    stillLayer.contents = image
    if still.kind == .still, store.snapshot.settings?.codec == .jpeg { showsVideo = false }
  }
  private static let log = Logger(subsystem: "ai.omnigent.remote-browser", category: "view")
}
#if os(macOS)
  extension RemoteBrowserView {
    override public var acceptsFirstResponder: Bool { true }
    override public func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    var hostWindow: NSWindow? { unsafe window }
    override public func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let trackingArea { removeTrackingArea(trackingArea) }
      let area = NSTrackingArea(rect: .zero,
        options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
        owner: self)
      addTrackingArea(area)
      trackingArea = area
    }
    private func forwardMouse(_ event: NSEvent, focus: Bool = false) {
      if focus { hostWindow?.makeFirstResponder(self) }
      guard let geometry, let pointer = InputTranslator.pointerInput(
          for: event, location: convert(event.locationInWindow, from: nil)) else { return }
      guard let input = RemoteInputMapping.mouse(pointer, geometry: geometry) else {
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
    override public func mouseDown(with event: NSEvent) { forwardMouse(event, focus: true) }
    override public func rightMouseDown(with event: NSEvent) { forwardMouse(event, focus: true) }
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
    override public func keyDown(with event: NSEvent) {
      if event.modifierFlags.contains(.command) {
        forwardKeyEvent(event)
      } else { textComposer.keyDown(event, context: inputContext) }
    }
    override public func keyUp(with event: NSEvent) { sendKeys(event) }
    override public func flagsChanged(with event: NSEvent) { sendKeys(event) }
    override public func performKeyEquivalent(with event: NSEvent) -> Bool {
      guard event.type == .keyDown, hostWindow?.firstResponder === self, store.canSendInput,
        event.modifierFlags.intersection([.command, .control, .option]) == .command,
        let key = event.charactersIgnoringModifiers?.lowercased(),
        Self.pageEditingKeys.contains(key) else { return super.performKeyEquivalent(with: event) }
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
    private static let pageEditingKeys: Set<String> = ["a", "c", "v", "x", "z"]
    private func sendKeys(_ event: NSEvent) {
      let characters = event.type == .flagsChanged ? "" : (event.characters ?? "")
      for key in RemoteInputMapping.keys(InputTranslator.keyInputs(for: event), characters: characters) {
        store.send(key)
      }
    }
    override public func resetCursorRects() {
      if let geometry { addCursorRect(geometry.contentRect, cursor: currentCursor) }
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
          image: image, hotSpot: NSPoint(x: custom.hotspotX * factor, y: custom.hotspotY * factor))
      }
      return store.snapshot.cursor.pageCursor.nsCursor
    }
  }
  extension RemoteBrowserView: TextInputSink {
    /// Sends a plain key.
    public func forwardKeyEvent(_ event: NSEvent) { sendKeys(event) }
    /// Sends committed text.
    public func commitText(_ text: String, replacementRange: NSRange) {
      store.send(
        ImeInput(op: .commit, text: text, selection: nil, replacement: ImeRange(replacementRange)))
    }
    /// Sends marked text.
    public func setComposition(_ text: String, selectedRange: NSRange, replacementRange: NSRange) {
      store.send(ImeInput(op: .setComposition, text: text, selection: ImeRange(selectedRange),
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
      textComposer.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
    }
    /// `NSTextInputClient`: commit marked text.
    public func unmarkText() { textComposer.unmarkText() }
    /// `NSTextInputClient`: whether text is marked.
    public func hasMarkedText() -> Bool { textComposer.hasMarkedText }
    /// `NSTextInputClient`: the marked range.
    public func markedRange() -> NSRange { textComposer.markedRange }
    /// `NSTextInputClient`: no selection is mirrored from the page.
    public func selectedRange() -> NSRange { NSRange(location: NSNotFound, length: 0) }
    /// `NSTextInputClient`: underline and background.
    public func validAttributesForMarkedText() -> [NSAttributedString.Key] {
      TextInputComposer.validAttributesForMarkedText
    }
    /// `NSTextInputClient`: page text is not mirrored.
    public func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?
    ) -> NSAttributedString? { nil }
    /// `NSTextInputClient`: not available for a remote page.
    public func characterIndex(for point: NSPoint) -> Int { NSNotFound }
    /// Places the input method at the visible remote caret, accounting for the letterbox.
    public func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
      guard let window = hostWindow else { return .zero }
      let rect = geometry?.contentRect ?? bounds
      var local = CGRect(x: rect.minX, y: rect.maxY, width: 0, height: 0)
      if let geometry, let caret = store.snapshot.textInput.caret,
        caret.x.isFinite, caret.y.isFinite, caret.width.isFinite, caret.height.isFinite,
        caret.width >= 0, caret.height >= 0 {
        let visible = CGRect(origin: geometry.viewPoint(for: CGPoint(x: caret.x, y: caret.y)),
          size: CGSize(width: caret.width * geometry.scale, height: caret.height * geometry.scale)
        ).intersection(rect)
        if !visible.isNull { local = visible }
      }
      return window.convertToScreen(convert(local, to: nil))
    }
    override public func doCommand(by selector: Selector) {}
  }
#else
  extension RemoteBrowserView {
    func installGestures() {
      touchInput = RemoteTouchController(view: self)
      (keyboardProxy.owner, keyboardProxy.frame) = (self, CGRect(x: 0, y: 0, width: 1, height: 1))
      addSubview(keyboardProxy)
    }
    override public var canBecomeFirstResponder: Bool { true }
    func cursorChanged() {}
    func toggleChromeKeyboard() {
      guard store.isChrome, store.canSendInput else { return }
      if keyboardProxy.isFirstResponder {
        keyboardProxy.resignFirstResponder()
        return
      }
      let toolbar = UIToolbar()
      toolbar.items = [.flexibleSpace(), UIBarButtonItem(systemItem: .done,
          primaryAction: UIAction { [weak self] _ in self?.keyboardProxy.resignFirstResponder() })]
      toolbar.sizeToFit()
      keyboardProxy.inputAccessoryView = toolbar
      keyboardProxy.becomeFirstResponder()
    }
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
      let recent = [lastTapAt, keyboardHiddenAt].compactMap(\.self).contains {
        ContinuousClock.now - $0 < .seconds(2)
      }
      if recent, !keyboardProxy.isFirstResponder { keyboardProxy.becomeFirstResponder() }
    }
    private func hideKeyboardIfStillUnfocused() {
      guard keyboardProxy.isFirstResponder, keyboardHide == nil else { return }
      keyboardHide = Task { [weak self] in
        guard (try? await Task.sleep(for: .milliseconds(400))) != nil, let self else { return }
        keyboardHide = nil
        guard store.snapshot.textInput.mode == .none, keyboardProxy.isFirstResponder else { return }
        keyboardHiddenAt = .now
        becomeFirstResponder()
      }
    }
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
        default: pending.append(character)
        }
      }
      flush()
    }
    func pressNamedKey(_ name: String, hidUsage: UInt32, text: String? = nil) {
      let base = KeyInput(
        kind: .rawKeyDown, macKeyCode: nil, hidUsage: hidUsage, code: nil, key: name, text: nil,
        modifiers: 0, repeat: false)
      store.send(base)
      if let text {
        var typed = base
        (typed.kind, typed.text) = (.char, text)
        store.send(typed)
      }
      var release = base
      release.kind = .keyUp
      store.send(release)
    }
    override public func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
      if !sendKeys(presses, down: true) { super.pressesBegan(presses, with: event) }
    }
    override public func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
      if !sendKeys(presses, down: false) { super.pressesEnded(presses, with: event) }
    }
    func sendKeys(_ presses: Set<UIPress>, down: Bool) -> Bool {
      guard store.canSendInput else { return false }
      var handled = false
      for press in presses {
        guard let key = press.key else { continue }
        if store.canEdit, key.modifierFlags.contains(.command),
          Self.editChords.contains(key.charactersIgnoringModifiers.lowercased())
        { continue }
        handled = true
        let usage = UInt32(key.keyCode.rawValue)
        let modifiers = Self.modifiers(key.modifierFlags).rawValue
        let name = RemoteInputMapping.namedKey(hidUsage: usage)
          ?? (key.characters.isEmpty ? "Unidentified" : key.characters)
        store.send(KeyInput(
            kind: down ? .rawKeyDown : .keyUp, macKeyCode: nil, hidUsage: usage, code: nil,
            key: name, text: nil, modifiers: modifiers, repeat: false))
        guard down, !key.modifierFlags.contains(.command) else { continue }
        let text = name == "Enter" ? "\r" : (name == key.characters ? key.characters : "")
        if !text.isEmpty {
          store.send(KeyInput(
              kind: .char, macKeyCode: nil, hidUsage: usage, code: nil, key: name, text: text,
              modifiers: modifiers, repeat: false))
        }
      }
      return handled
    }
    private static let editChords: Set<String> = ["a", "c", "v", "x", "z"]
    private static func modifiers(_ flags: UIKeyModifierFlags) -> RemoteModifiers {
      let pairs: [(UIKeyModifierFlags, RemoteModifiers)] = [
        (.shift, .shift), (.control, .control), (.alternate, .alt), (.command, .meta),
        (.alphaShift, .capsLock)]
      return pairs.reduce(into: []) { if flags.contains($1.0) { $0.insert($1.1) } }
    }
    // swiftlint:disable:next discouraged_optional_collection
    override public var keyCommands: [UIKeyCommand]? {
      guard store.canEdit else { return [] }
      return [
        UIKeyCommand(title: "Undo", action: #selector(remoteUndo), input: "z", modifierFlags: .command),
        UIKeyCommand(title: "Redo", action: #selector(remoteRedo), input: "z",
          modifierFlags: [.command, .shift])]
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
      touchInput?.presentEditMenuSoon()
    }
  }
#endif
