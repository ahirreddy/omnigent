public import AppKit
internal import IOSurface
internal import OWLProtocol
internal import Observation
internal import OmnigentInput
public import QuartzCore
internal import os

/// Embeds a `WebView`: shows its layers, forwards user input through its renderer, reports
/// geometry, visibility and focus, and overlays start-up progress or a recoverable error.
public final class WebLayerView: NSView {
  /// The view being displayed.
  public let webView: WebView
  private let surface: WebSurfaceView
  private var overlay: WebViewStatusOverlay?

  /// Creates the view.
  public init(webView: WebView) {
    self.webView = webView
    surface = WebSurfaceView(webView: webView)
    super.init(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
    surface.frame = bounds
    surface.autoresizingMask = [.width, .height]
    addSubview(surface)
    observeStatus()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    nil
  }

  /// The view that takes typing for the page, for a host that decides when the page gets the
  /// keyboard. Chromium is told it has focus while this is the window's first responder.
  public var keyboardView: NSView { surface }

  /// Gives keyboard focus to the page.
  public func focusPage() {
    surface.takeKeyboard()
  }

  private func observeStatus() {
    switch webView.status {
    case .live, .closed:
      overlay?.removeFromSuperview()
    case .creating, .waitingForHost, .unavailable:
      let overlay = overlay ?? WebViewStatusOverlay(webView: webView)
      self.overlay = overlay
      overlay.refresh()
      if unsafe overlay.superview == nil {
        overlay.frame = bounds
        addSubview(overlay)
      }
    }
    withObservationTracking {
      _ = webView.status
    } onChange: { [weak self] in
      Task { @MainActor in self?.observeStatus() }
    }
  }
}

/// The layer-hosting surface that receives input. IME composition is in
/// `WebSurfaceView+TextInput.swift`, drag and drop in `WebSurfaceView+Drag.swift`.
class WebSurfaceView: NSView {
  let webView: WebView
  private var redispatching = false
  private var trackingArea: NSTrackingArea?
  private var windowObservers: [any NSObjectProtocol] = []
  /// IME state between `setMarkedText`, `insertText` and the key-down that caused them.
  let textComposer = TextInputComposer()
  /// The page-started drag in flight, if any.
  var pageDrag: WebDragStart?
  /// The most recent mouse-down, which a page-started drag needs to begin.
  var lastMouseDown: NSEvent?

  init(webView: WebView) {
    self.webView = webView
    super.init(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
    layer = CALayer()
    wantsLayer = true
    layer?.addSublayer(webView.layerHost.rootLayer)
    textComposer.sink = self
    webView.renderer.onUnhandledKeyEvent = { [weak self] event in self?.redispatch(event) }
    webView.onStartDrag = { [weak self] start in self?.beginPageDrag(start) }
    webView.surfaceState = { [weak self] in self?.surfaceState ?? WebSurfaceState() }
    registerForDraggedTypes(Self.acceptedDragTypes)
    observeCursor()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    nil
  }

  override var isFlipped: Bool { true }
  override var acceptsFirstResponder: Bool { true }

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  override func becomeFirstResponder() -> Bool {
    webView.setFocused(true)
    return true
  }

  override func resignFirstResponder() -> Bool {
    webView.setFocused(false)
    return true
  }

  /// Makes this view the window's first responder, and says so in the log when the window
  /// refuses: typing then goes somewhere else while the page looks ready for it.
  func takeKeyboard() {
    guard let window = hostWindow, !window.makeFirstResponder(self) else { return }
    webView.logFreezeTransition("keyboard-refused")
  }

  /// Whether clicks and typing can reach the page, for freeze diagnostics.
  var surfaceState: WebSurfaceState {
    guard let window = hostWindow else { return WebSurfaceState(isHidden: isHidden) }
    let responder = window.firstResponder
    return WebSurfaceState(
      inWindow: true, windowVisible: window.occlusionState.contains(.visible),
      windowIsKey: window.isKeyWindow, isHidden: isHiddenOrHasHiddenAncestor,
      isFirstResponder: responder === self,
      firstResponder: responder.map { String(describing: type(of: $0)) } ?? "none")
  }

  // MARK: Geometry

  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    reportGeometry()
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    reportGeometry()
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    for observer in windowObservers {
      NotificationCenter.default.removeObserver(observer)
    }
    windowObservers.removeAll()
    if let window = hostWindow {
      let center = NotificationCenter.default
      for name in [NSWindow.didMoveNotification, NSWindow.didChangeOcclusionStateNotification] {
        windowObservers.append(
          center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reportGeometry() }
          })
      }
    }
    reportGeometry()
  }

  override func viewDidHide() {
    super.viewDidHide()
    reportGeometry()
  }

  override func viewDidUnhide() {
    super.viewDidUnhide()
    reportGeometry()
  }

  private func reportGeometry() {
    webView.layerHost.layout(bounds: bounds)
    guard let window = hostWindow else {
      webView.setVisible(false)
      return
    }
    let screenRect = window.convertToScreen(convert(bounds, to: nil))
    let primaryHeight = NSScreen.screens.first?.frame.maxY ?? screenRect.maxY
    webView.updateGeometry(
      size: bounds.size, scale: window.backingScaleFactor,
      screenOrigin: CGPoint(x: screenRect.minX, y: primaryHeight - screenRect.maxY))
    webView.setVisible(window.occlusionState.contains(.visible) && !isHiddenOrHasHiddenAncestor)
  }

  // MARK: Mouse

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let trackingArea { removeTrackingArea(trackingArea) }
    let area = NSTrackingArea(
      rect: .zero,
      options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
      owner: self)
    addTrackingArea(area)
    trackingArea = area
  }

  private func forwardMouse(_ event: NSEvent) {
    webView.renderer.forwardMouseEvent(event, location: convert(event.locationInWindow, from: nil))
  }

  override func mouseDown(with event: NSEvent) {
    takeKeyboard()
    lastMouseDown = event
    forwardMouse(event)
  }

  override func mouseUp(with event: NSEvent) { forwardMouse(event) }
  override func mouseDragged(with event: NSEvent) { forwardMouse(event) }
  override func mouseMoved(with event: NSEvent) { forwardMouse(event) }
  override func mouseEntered(with event: NSEvent) { forwardMouse(event) }
  override func mouseExited(with event: NSEvent) { forwardMouse(event) }

  override func rightMouseDown(with event: NSEvent) {
    takeKeyboard()
    forwardMouse(event)
  }

  override func rightMouseUp(with event: NSEvent) { forwardMouse(event) }
  override func rightMouseDragged(with event: NSEvent) { forwardMouse(event) }
  override func otherMouseDown(with event: NSEvent) { forwardMouse(event) }
  override func otherMouseUp(with event: NSEvent) { forwardMouse(event) }
  override func otherMouseDragged(with event: NSEvent) { forwardMouse(event) }
  override func scrollWheel(with event: NSEvent) { forwardMouse(event) }

  // MARK: Keyboard

  override func keyDown(with event: NSEvent) {
    guard !redispatching else {
      super.keyDown(with: event)
      return
    }
    // Command chords never compose text; everything else goes through the input context so
    // input methods and dead keys work (protocol 1.1 hosts).
    guard webView.session.supportsBrowserUI, !event.modifierFlags.contains(.command) else {
      webView.renderer.forwardKeyEvent(event)
      return
    }
    textComposer.keyDown(event, context: inputContext)
  }

  override func keyUp(with event: NSEvent) {
    guard !redispatching else {
      super.keyUp(with: event)
      return
    }
    webView.renderer.forwardKeyEvent(event)
  }

  override func flagsChanged(with event: NSEvent) {
    webView.renderer.forwardKeyEvent(event)
  }

  /// The page gets the first chance at key equivalents, as in Chromium; ones it does not handle
  /// come back through `redispatch`.
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    guard !redispatching, event.type == .keyDown, hostWindow?.firstResponder === self,
      webView.status == .live
    else {
      return super.performKeyEquivalent(with: event)
    }
    webView.renderer.forwardKeyEvent(event)
    return true
  }

  private func redispatch(_ event: NSEvent) {
    // The host returns every key-down the page did not consume, typed characters and modifier
    // keys pressed by themselves included. AppKit never treats those as shortcuts, and neither
    // does this.
    guard !UnhandledKeyRouting.isModifierKey(event), !UnhandledKeyRouting.typesText(event) else {
      return
    }
    redispatching = true
    defer { redispatching = false }
    // The window's toolbar shortcuts (Find, Zoom) take precedence over the main menu.
    if event.modifierFlags.contains(.command), hostWindow?.performKeyEquivalent(with: event) == true
    {
      return
    }
    if let menu = NSApp.mainMenu, UnhandledKeyRouting.mayOffer(event, to: menu),
      menu.performKeyEquivalent(with: event)
    {
      return
    }
    unsafe nextResponder?.keyDown(with: event)
  }

  // MARK: Cursor

  override func resetCursorRects() {
    addCursorRect(bounds, cursor: Self.nsCursor(webView.cursor))
  }

  private func observeCursor() {
    withObservationTracking {
      _ = webView.cursor
    } onChange: { [weak self] in
      Task { @MainActor in
        guard let self else { return }
        self.hostWindow?.invalidateCursorRects(for: self)
        if let window = self.hostWindow {
          self.updateCursor(
            pointerAt: self.convert(window.mouseLocationOutsideOfEventStream, from: nil))
        }
        self.observeCursor()
      }
    }
  }

  /// Shows the page's cursor at once when the pointer, at `point`, is over the view.
  func updateCursor(pointerAt point: CGPoint) {
    if bounds.contains(point) {
      Self.nsCursor(webView.cursor).set()
    }
  }

  private static func nsCursor(_ cursor: WebCursor) -> NSCursor {
    switch cursor {
    case .pointer, .wait, .none: .arrow
    case .hand: .pointingHand
    case .iBeam: .iBeam
    case .crosshair: .crosshair
    case .help: .arrow
    case .resizeLeftRight: .resizeLeftRight
    case .resizeUpDown: .resizeUpDown
    case .notAllowed: .operationNotAllowed
    case .grab: .openHand
    case .grabbing: .closedHand
    }
  }
}

extension NSView {
  /// `NSView.window` is `unowned(unsafe)`; AppKit keeps it valid while the view is in a window,
  /// and these views only read it on the main thread during their own callbacks.
  var hostWindow: NSWindow? { unsafe window }
}

/// Drag and drop in both directions (protocol 1.1). Drops into the page become Chromium drag
/// target events; a drag the page starts becomes a native `NSDraggingSession`, so content can
/// leave for Finder and other apps. See DESIGN.md, "Input".
extension WebSurfaceView: NSDraggingSource {
  static let acceptedDragTypes: [NSPasteboard.PasteboardType] = [.fileURL, .URL, .string, .html]

  /// What the pasteboard of an incoming drag carries.
  static func dragData(from pasteboard: NSPasteboard) -> WebDragData {
    // AppKit's reader resolves Finder's file-reference URLs; it takes the class object.
    // swiftlint:disable:next legacy_objc_type
    let classes: [AnyClass] = [NSURL.self]
    let files =
      pasteboard.readObjects(forClasses: classes, options: [.urlReadingFileURLsOnly: true])
      as? [URL] ?? []
    return WebDragData(
      text: pasteboard.string(forType: .string), html: pasteboard.string(forType: .html),
      url: pasteboard.string(forType: .URL), paths: files.map(\.path))
  }

  private func viewPoint(_ sender: any NSDraggingInfo) -> CGPoint {
    convert(sender.draggingLocation, from: nil)
  }

  /// The operation to report to AppKit: the page's last answer, or copy until it answers.
  private func acceptedOperation(_ sender: any NSDraggingInfo) -> NSDragOperation {
    let offered = sender.draggingSourceOperationMask
    let page = webView.dragOperation.dragOperation
    if !page.isEmpty { return page.intersection(offered) }
    return offered.contains(.copy) ? .copy : offered
  }

  override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
    guard webView.session.supportsBrowserUI else { return [] }
    webView.renderer.dragEntered(
      Self.dragData(from: sender.draggingPasteboard), at: viewPoint(sender),
      operations: WebDragOperations(sender.draggingSourceOperationMask),
      modifiers: NSEvent.modifierFlags)
    return acceptedOperation(sender)
  }

  override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
    guard webView.session.supportsBrowserUI else { return [] }
    webView.renderer.dragUpdated(
      at: viewPoint(sender), operations: WebDragOperations(sender.draggingSourceOperationMask),
      modifiers: NSEvent.modifierFlags)
    return acceptedOperation(sender)
  }

  override func draggingExited(_ sender: (any NSDraggingInfo)?) {
    webView.renderer.dragExited()
  }

  override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    webView.session.supportsBrowserUI
  }

  override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    webView.renderer.performDrop(at: viewPoint(sender), modifiers: NSEvent.modifierFlags)
    return true
  }

  // MARK: Page-started drags

  func beginPageDrag(_ start: WebDragStart) {
    guard let event = lastMouseDown, pageDrag == nil else {
      Logger.view.error("The page started a drag without a mouse-down to begin it from.")
      webView.renderer.dragSourceEnded(at: start.location, operation: [])
      return
    }
    // AppKit raises on a dragging item that writes nothing, which ends the app: a draggable
    // element whose page gives it no text, link or file is such a drag, so it ends here.
    guard Self.writesToPasteboard(start.data) else {
      Logger.view.notice("The page started a drag with nothing for the pasteboard; it was ended.")
      webView.renderer.dragSourceEnded(at: start.location, operation: [])
      return
    }
    pageDrag = start
    beginDraggingSession(with: [Self.draggingItem(for: start)], event: event, source: self)
  }

  /// Whether a drag of `data` would put anything on the pasteboard.
  static func writesToPasteboard(_ data: WebDragData) -> Bool {
    guard let item = pasteboardWriter(for: data) as? NSPasteboardItem else { return true }
    return !item.types.isEmpty
  }

  /// What the pointer carries: the page's image, or a placeholder when it gave none or a bad one.
  static func draggingItem(for start: WebDragStart) -> NSDraggingItem {
    let item = NSDraggingItem(pasteboardWriter: pasteboardWriter(for: start.data))
    let image = start.image.flatMap(NSImage.init(data:)) ?? placeholderImage
    item.setDraggingFrame(CGRect(origin: start.location, size: image.size), contents: image)
    return item
  }

  /// A file wins over text, so Finder receives the file; otherwise text, HTML and the link.
  static func pasteboardWriter(for data: WebDragData) -> any NSPasteboardWriting {
    let item = NSPasteboardItem()
    if let path = data.paths.first {
      item.setString(URL(fileURLWithPath: path).absoluteString, forType: .fileURL)
      return item
    }
    if let text = data.text { item.setString(text, forType: .string) }
    if let html = data.html { item.setString(html, forType: .html) }
    if let url = data.url {
      item.setString(url, forType: .URL)
      if data.text == nil { item.setString(url, forType: .string) }
    }
    return item
  }

  private static var placeholderImage: NSImage {
    NSImage(systemSymbolName: "doc", accessibilityDescription: "Dragged content")
      ?? NSImage(size: NSSize(width: 32, height: 32))
  }

  func draggingSession(
    _ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext
  ) -> NSDragOperation {
    pageDragOperations
  }

  /// What the page's own drag allows; nothing once it has ended.
  var pageDragOperations: NSDragOperation {
    pageDrag?.operations.dragOperation ?? []
  }

  func draggingSession(
    _ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation
  ) {
    pageDragEnded(at: screenPoint, operation: operation)
  }

  /// Tells the page where its drag ended, in the view's coordinates.
  func pageDragEnded(at screenPoint: NSPoint, operation: NSDragOperation) {
    pageDrag = nil
    var point = CGPoint.zero
    if let window = hostWindow {
      point = convert(window.convertPoint(fromScreen: screenPoint), from: nil)
    }
    webView.renderer.dragSourceEnded(at: point, operation: WebDragOperations(operation))
  }
}

/// The Edit menu's actions, run in the page. Blink on macOS leaves ⌘Z, ⌘X, ⌘C, ⌘V and ⌘A to the
/// embedder's menu: the page sees the key first, and one it does not consume comes back through
/// `redispatch` to the menu item, whose action lands here. See DESIGN.md, "Editing commands".
extension WebSurfaceView: NSUserInterfaceValidations {
  /// The editing command an Edit menu action stands for, or nil for any other action.
  static func editingCommand(for action: Selector?) -> WebEditingCommand? {
    switch action {
    case #selector(undo(_:)): .undo
    case #selector(redo(_:)): .redo
    case #selector(cut(_:)): .cut
    case #selector(copy(_:)): .copy
    case #selector(paste(_:)): .paste
    case #selector(pasteAsPlainText(_:)): .pasteAndMatchStyle
    case #selector(delete(_:)): .delete
    case #selector(selectAll(_:)): .selectAll
    default: nil
    }
  }

  /// Whether the Edit menu acts on the page: this view has the keyboard, and the page is live
  /// on a host that runs editing commands.
  var editsPage: Bool {
    hostWindow?.firstResponder === self && webView.canPerformEditingCommands
  }

  /// Enables the Edit menu's items for the page. Like Chromium, it does not ask the page what
  /// is selected or undoable: a page may handle a command however it likes.
  func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
    Self.editingCommand(for: item.action) == nil || editsPage
  }

  /// Undoes in the page. Answering here keeps the window's own undo manager out of it.
  @objc func undo(_ sender: Any?) { webView.performEditingCommand(.undo) }
  /// Redoes in the page.
  @objc func redo(_ sender: Any?) { webView.performEditingCommand(.redo) }
  /// Cuts the page's selection to the pasteboard.
  @objc func cut(_ sender: Any?) { webView.performEditingCommand(.cut) }
  /// Copies the page's selection to the pasteboard.
  @objc func copy(_ sender: Any?) { webView.performEditingCommand(.copy) }
  /// Pastes the pasteboard into the page.
  @objc func paste(_ sender: Any?) { webView.performEditingCommand(.paste) }
  /// Paste and Match Style: pastes the pasteboard's text without its formatting.
  @objc func pasteAsPlainText(_ sender: Any?) {
    webView.performEditingCommand(.pasteAndMatchStyle)
  }
  /// Deletes the page's selection.
  @objc func delete(_ sender: Any?) { webView.performEditingCommand(.delete) }
  /// Selects everything in the page's focused frame or text field.
  override func selectAll(_ sender: Any?) { webView.performEditingCommand(.selectAll) }
}

/// The composer's results go to the page's renderer.
extension WebSurfaceView: TextInputSink {
  func forwardKeyEvent(_ event: NSEvent) {
    webView.renderer.forwardKeyEvent(event)
  }

  func commitText(_ text: String, replacementRange: NSRange) {
    webView.renderer.commitText(text, replacementRange: replacementRange)
  }

  func setComposition(_ text: String, selectedRange: NSRange, replacementRange: NSRange) {
    webView.renderer.setComposition(
      text, selectedRange: selectedRange, replacementRange: replacementRange)
  }

  func finishComposing(keepSelection: Bool) {
    webView.renderer.finishComposing(keepSelection: keepSelection)
  }

  func cancelComposition() {
    webView.renderer.cancelComposition()
  }
}

/// IME composition through `NSTextInputClient`; the state machine is the shared
/// `TextInputComposer`. See DESIGN.md, "Input".
extension WebSurfaceView: NSTextInputClient {
  func insertText(_ string: Any, replacementRange: NSRange) {
    textComposer.insertText(string, replacementRange: replacementRange)
  }

  func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
    textComposer.setMarkedText(
      string, selectedRange: selectedRange, replacementRange: replacementRange)
  }

  func unmarkText() {
    textComposer.unmarkText()
  }

  func hasMarkedText() -> Bool {
    textComposer.hasMarkedText
  }

  func markedRange() -> NSRange {
    textComposer.markedRange
  }

  func selectedRange() -> NSRange {
    webView.selectedRange
  }

  func validAttributesForMarkedText() -> [NSAttributedString.Key] {
    TextInputComposer.validAttributesForMarkedText
  }

  func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?)
    -> NSAttributedString?
  {
    // Only the selection is mirrored from the page; other text is not available here.
    range == webView.selectedRange ? NSAttributedString(string: webView.selectedText) : nil
  }

  func characterIndex(for point: NSPoint) -> Int {
    NSNotFound
  }

  /// Positions the candidate window under the composition, using the character rects the host
  /// reports (`ImeCompositionChanged`).
  func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
    let rects = webView.compositionCharacterRects
    let local: CGRect
    if rects.isEmpty {
      local = CGRect(x: 0, y: bounds.height, width: 0, height: 0)
    } else {
      let index = min(max(0, range.location == NSNotFound ? 0 : range.location), rects.count - 1)
      local = rects[index]
    }
    guard let window = hostWindow else { return .zero }
    return window.convertToScreen(convert(local, to: nil))
  }

  override func doCommand(by selector: Selector) {
    // Editing commands (arrows, delete, return) reach the page as the key events `keyDown`
    // forwards when no text was inserted.
  }
}

/// The page owns the available space. A long host error scrolls inside it without resizing the pane.
final class WebViewStatusOverlay: NSView {
  private let webView: WebView
  private let symbol = NSImageView()
  private let spinner = NSProgressIndicator()
  private let title = NSTextField(wrappingLabelWithString: "")
  private let detail = NSTextField(wrappingLabelWithString: "")
  private let scroller = NSScrollView()
  private let retry = NSButton(title: "Reload", target: nil, action: nil)
  override var isFlipped: Bool { true }

  init(webView: WebView) {
    self.webView = webView
    super.init(frame: .zero)
    autoresizingMask = [.width, .height]
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    spinner.style = .spinning
    spinner.controlSize = .regular
    spinner.setAccessibilityLabel("Starting Chromium…")
    symbol.image = NSImage(
      systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)?
      .withSymbolConfiguration(.init(pointSize: 32, weight: .regular))
    symbol.contentTintColor = .secondaryLabelColor
    symbol.setAccessibilityElement(false)
    title.alignment = .center
    detail.textColor = .secondaryLabelColor
    detail.isSelectable = true
    detail.alignment = .center
    scroller.documentView = detail
    scroller.drawsBackground = false
    scroller.hasVerticalScroller = true
    scroller.autohidesScrollers = true
    retry.bezelStyle = .rounded
    retry.bezelColor = .controlAccentColor
    retry.target = self
    retry.action = #selector(reload)
    retry.setAccessibilityIdentifier("weblayer.reload")
    for control in [spinner, symbol, title, scroller, retry] as [NSView] { addSubview(control) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func refresh() {
    let failed: Bool
    if case .unavailable(let error) = webView.status {
      failed = true
      detail.stringValue = error.localizedDescription
      scroller.contentView.scroll(to: .zero)
    } else {
      failed = false
    }
    setAccessibilityIdentifier(failed ? "weblayer.unavailable" : "weblayer.starting")
    title.stringValue = failed ? "This page stopped" : "Starting Chromium…"
    title.font =
      failed ? .preferredFont(forTextStyle: .title2) : .preferredFont(forTextStyle: .body)
    title.textColor = failed ? .labelColor : .secondaryLabelColor
    title.setAccessibilityElement(failed)
    spinner.isHidden = failed
    for control in [symbol, scroller, retry] as [NSView] { control.isHidden = !failed }
    updateSpinner()
    needsLayout = true
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    updateSpinner()
  }

  private func updateSpinner() {
    if hostWindow != nil && !spinner.isHidden {
      spinner.startAnimation(nil)
    } else {
      spinner.stopAnimation(nil)
    }
  }

  @objc private func reload() { webView.reload() }

  override func draw(_ dirtyRect: NSRect) {
    NSColor.windowBackgroundColor.setFill()
    dirtyRect.fill()
  }

  override func layout() {
    super.layout()
    let width = max(1, min(460, bounds.width - 24))
    let area = CGRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude)
    let labelHeight = ceil(title.cell?.cellSize(forBounds: area).height ?? 0)
    let leading = floor((bounds.width - width) / 2)
    let failed = !retry.isHidden
    let iconSize: CGFloat = failed ? 40 : 24
    let buttonHeight = ceil(retry.intrinsicContentSize.height)
    let chrome = iconSize + 8 + labelHeight + (failed ? 24 + buttonHeight : 0)
    let message = failed ? ceil(detail.cell?.cellSize(forBounds: area).height ?? 0) : 0
    let visible = min(message, max(0, bounds.height - chrome - 16))
    let top = floor((bounds.height - chrome - visible) / 2)
    let icon: NSView = failed ? symbol : spinner
    icon.frame = CGRect(
      x: floor((bounds.width - iconSize) / 2), y: top, width: iconSize, height: iconSize)
    title.frame = CGRect(x: leading, y: icon.frame.maxY + 8, width: width, height: labelHeight)
    guard failed else { return }
    scroller.frame = CGRect(x: leading, y: title.frame.maxY + 8, width: width, height: visible)
    let textWidth = max(1, scroller.contentSize.width)
    let textBounds = CGRect(x: 0, y: 0, width: textWidth, height: .greatestFiniteMagnitude)
    detail.frame = CGRect(
      x: 0, y: 0, width: textWidth,
      height: ceil(detail.cell?.cellSize(forBounds: textBounds).height ?? 0))
    retry.frame = CGRect(
      x: floor((bounds.width - 96) / 2), y: scroller.frame.maxY + 16, width: 96,
      height: buttonHeight)
  }
}

/// The client side of compositing: owns the layer tree a view displays and applies the
/// compositing information the host sends.
///
/// - Remote-layer mode: one `CALayerHost` sublayer showing the host's `CAContext`, which already
///   contains the page and any popup.
/// - IOSurface mode: a page layer and a popup layer whose contents are the IOSurfaces the host
///   sends per frame.
public final class LayerHost {
  /// Add this layer to the hosting view. Its geometry is flipped (top-left origin).
  public let rootLayer = CALayer()
  /// The mode of the content currently attached, if any.
  public private(set) var mode: RenderMode?

  private var remoteLayer: CALayer?
  private let pageLayer = CALayer()
  private let popupLayer = CALayer()
  private var pageSurfaceID: UInt32 = 0
  private var popupSurfaceID: UInt32 = 0
  private var popupVisible = false
  private var popupOrigin = CGPoint.zero

  /// Whether this macOS still provides the private `CALayerHost` class used by remote-layer mode.
  public static var isRemoteLayerSupported: Bool {
    guard let layerClass = NSClassFromString("CALayerHost") as? CALayer.Type else { return false }
    return layerClass.instancesRespond(to: NSSelectorFromString("setContextId:"))
  }

  /// The private class embedding the host's context. A test names a missing one.
  var remoteLayerClassName = "CALayerHost"

  init() {
    rootLayer.isGeometryFlipped = true
    rootLayer.masksToBounds = true
    rootLayer.backgroundColor = NSColor.white.cgColor
    for layer in [pageLayer, popupLayer] {
      layer.anchorPoint = .zero
      layer.contentsGravity = .resize
      layer.isHidden = true
      rootLayer.addSublayer(layer)
    }
  }

  /// Whether content given to this host can reach the screen: it is attached, its root is in a
  /// view's layer, and it has a size.
  var isShowable: Bool {
    mode != nil && rootLayer.superlayer != nil && !rootLayer.bounds.isEmpty
  }

  /// The above as `key:value` pairs, for freeze diagnostics.
  var stateText: String {
    "mode:\(mode?.rawValue ?? "none"),in_view:\(rootLayer.superlayer == nil ? 0 : 1)"
      + ",size:\(Int(rootLayer.bounds.width))x\(Int(rootLayer.bounds.height))"
  }

  /// Sizes the root (and the remote layer) to the view.
  func layout(bounds: CGRect) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    rootLayer.frame = bounds
    remoteLayer?.frame = CGRect(origin: .zero, size: bounds.size)
    CATransaction.commit()
  }

  /// Remote-layer mode: embeds the host's CAContext.
  func attachRemoteContext(_ contextID: UInt32) throws(WebLayerError) {
    guard let layerClass = NSClassFromString(remoteLayerClassName) as? CALayer.Type,
      layerClass.instancesRespond(to: NSSelectorFromString("setContextId:"))
    else {
      throw .renderingUnavailable("CALayerHost is not available on this macOS version.")
    }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    remoteLayer?.removeFromSuperlayer()
    let layer = layerClass.init()
    layer.setValue(contextID, forKey: "contextId")
    layer.anchorPoint = .zero
    layer.frame = CGRect(origin: .zero, size: rootLayer.bounds.size)
    rootLayer.addSublayer(layer)
    remoteLayer = layer
    pageLayer.isHidden = true
    popupLayer.isHidden = true
    CATransaction.commit()
    mode = .remoteLayer
  }

  /// IOSurface mode: shows a new frame. Returns the surface IDs the client no longer displays,
  /// which the host may reuse.
  func present(_ frame: SurfaceFrame) -> [UInt32] {
    var released: [UInt32] = []
    let width = frame.pixelSize.width / frame.scale
    let height = frame.pixelSize.height / frame.scale
    // CALayer raises on a frame that is not a number.
    let size = width.isFinite && height.isFinite ? CGSize(width: width, height: height) : .zero
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    if frame.layer == .popup {
      if popupSurfaceID != 0, popupSurfaceID != frame.surfaceID { released.append(popupSurfaceID) }
      popupSurfaceID = frame.surfaceID
      popupOrigin =
        frame.popupOrigin.x.isFinite && frame.popupOrigin.y.isFinite ? frame.popupOrigin : .zero
      popupVisible = frame.popupVisible
      popupLayer.contents = frame.surface
      popupLayer.frame = CGRect(origin: popupOrigin, size: size)
      popupLayer.isHidden = !popupVisible
    } else {
      if pageSurfaceID != 0, pageSurfaceID != frame.surfaceID { released.append(pageSurfaceID) }
      pageSurfaceID = frame.surfaceID
      pageLayer.contents = frame.surface
      pageLayer.frame = CGRect(origin: .zero, size: size)
      pageLayer.isHidden = false
    }
    CATransaction.commit()
    mode = .ioSurface
    return released
  }

  /// IOSurface mode: shows or hides the popup. Returns the popup surface to release on hide.
  func setPopupVisible(_ visible: Bool) -> UInt32? {
    popupVisible = visible
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    popupLayer.isHidden = !visible
    var released: UInt32?
    if !visible {
      popupLayer.contents = nil
      if popupSurfaceID != 0 { released = popupSurfaceID }
      popupSurfaceID = 0
    }
    CATransaction.commit()
    return released
  }

  /// Drops all content, for example when the host exits.
  func reset() {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    remoteLayer?.removeFromSuperlayer()
    remoteLayer = nil
    for layer in [pageLayer, popupLayer] {
      layer.contents = nil
      layer.isHidden = true
    }
    CATransaction.commit()
    pageSurfaceID = 0
    popupSurfaceID = 0
    popupVisible = false
    mode = nil
  }
}

/// One IOSurface-mode frame from the host.
struct SurfaceFrame {
  let surface: IOSurfaceRef
  /// The host's ID for the surface, acknowledged when the client stops showing it.
  let surfaceID: UInt32
  let layer: OWLLayer
  let pixelSize: CGSize
  let scale: Double
  /// Popup frames only: where the popup sits, in view points.
  let popupOrigin: CGPoint
  /// Popup frames only: whether the popup is open.
  let popupVisible: Bool
}
