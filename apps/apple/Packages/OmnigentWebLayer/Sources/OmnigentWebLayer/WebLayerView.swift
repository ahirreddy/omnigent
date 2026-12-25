public import AppKit
internal import IOSurface
internal import OWLProtocol
internal import Observation
internal import OmnigentInput
public import QuartzCore
internal import os

/// Embeds a `WebView`, forwarding user input and displaying status overlays.
public final class WebLayerView: NSView {
  /// The view being displayed.
  public let webView: WebView
  private let surface: WebSurfaceView
  private var overlay: WebViewStatusOverlay?
  /// Creates the view.
  public init(webView: WebView) {
    (self.webView, surface) = (webView, WebSurfaceView(webView: webView))
    super.init(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
    (surface.frame, surface.autoresizingMask) = (bounds, [.width, .height])
    addSubview(surface)
    observeStatus()
  }
  @available(*, unavailable) required init?(coder: NSCoder) { nil }
  /// The view that takes keyboard input for the page.
  public var keyboardView: NSView { surface }
  /// Gives keyboard focus to the page.
  public func focusPage() { surface.takeKeyboard() }
  private func observeStatus() {
    switch webView.status {
    case .live, .closed: overlay?.removeFromSuperview()
    case .creating, .waitingForHost, .unavailable:
      let overlay = overlay ?? WebViewStatusOverlay(webView: webView)
      self.overlay = overlay
      overlay.refresh()
      if unsafe overlay.superview == nil {
        overlay.frame = bounds
        addSubview(overlay)
      }
    }
    withObservationTracking { _ = webView.status } onChange: { [weak self] in
      Task { @MainActor in self?.observeStatus() }
    }
  }
}
class WebSurfaceView: NSView {
  let webView: WebView
  private var redispatching = false
  private var trackingArea: NSTrackingArea?
  private var windowObservers: [any NSObjectProtocol] = []
  let textComposer = TextInputComposer()
  var pageDrag: WebDragStart?
  var lastMouseDown: NSEvent?
  init(webView: WebView) {
    self.webView = webView
    super.init(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
    (layer, wantsLayer) = (CALayer(), true)
    layer?.addSublayer(webView.layerHost.rootLayer)
    textComposer.sink = self
    webView.renderer.onUnhandledKeyEvent = { [weak self] in self?.redispatch($0) }
    webView.onStartDrag = { [weak self] in self?.beginPageDrag($0) }
    webView.surfaceState = { [weak self] in self?.surfaceState ?? WebSurfaceState() }
    registerForDraggedTypes(Self.acceptedDragTypes)
    observeCursor()
  }
  @available(*, unavailable) required init?(coder: NSCoder) { nil }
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
  func takeKeyboard() {
    if let window = hostWindow, !window.makeFirstResponder(self) {
      webView.logFreezeTransition("keyboard-refused")
    }
  }
  var surfaceState: WebSurfaceState {
    guard let window = hostWindow else { return WebSurfaceState(isHidden: isHidden) }
    let responder = window.firstResponder
    return WebSurfaceState(inWindow: true, windowVisible: window.occlusionState.contains(.visible),
      windowIsKey: window.isKeyWindow, isHidden: isHiddenOrHasHiddenAncestor,
      isFirstResponder: responder === self,
      firstResponder: responder.map { String(describing: type(of: $0)) } ?? "none")
  }
  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    reportGeometry()
  }
  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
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
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    for observer in windowObservers { NotificationCenter.default.removeObserver(observer) }
    windowObservers.removeAll()
    if let window = hostWindow {
      windowObservers = [NSWindow.didMoveNotification, NSWindow.didChangeOcclusionStateNotification,
      ].map {
        NotificationCenter.default.addObserver(forName: $0, object: window, queue: .main) {
          [weak self] _ in MainActor.assumeIsolated { self?.reportGeometry() }
        }
      }
    }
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
    webView.updateGeometry(size: bounds.size, scale: window.backingScaleFactor,
      screenOrigin: CGPoint(x: screenRect.minX, y: primaryHeight - screenRect.maxY))
    webView.setVisible(window.occlusionState.contains(.visible) && !isHiddenOrHasHiddenAncestor)
  }
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let trackingArea { removeTrackingArea(trackingArea) }
    let area = NSTrackingArea(
      rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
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
  override func rightMouseDown(with event: NSEvent) {
    takeKeyboard()
    forwardMouse(event)
  }
  override func mouseUp(with event: NSEvent) { forwardMouse(event) }
  override func mouseDragged(with event: NSEvent) { forwardMouse(event) }
  override func mouseMoved(with event: NSEvent) { forwardMouse(event) }
  override func mouseEntered(with event: NSEvent) { forwardMouse(event) }
  override func mouseExited(with event: NSEvent) { forwardMouse(event) }
  override func rightMouseUp(with event: NSEvent) { forwardMouse(event) }
  override func rightMouseDragged(with event: NSEvent) { forwardMouse(event) }
  override func otherMouseDown(with event: NSEvent) { forwardMouse(event) }
  override func otherMouseUp(with event: NSEvent) { forwardMouse(event) }
  override func otherMouseDragged(with event: NSEvent) { forwardMouse(event) }
  override func scrollWheel(with event: NSEvent) { forwardMouse(event) }
  override func keyDown(with event: NSEvent) {
    guard !redispatching else {
      super.keyDown(with: event)
      return
    }
    guard webView.session.supportsBrowserUI, !event.modifierFlags.contains(.command) else {
      webView.renderer.forwardKeyEvent(event)
      return
    }
    textComposer.keyDown(event, context: inputContext)
  }
  override func keyUp(with event: NSEvent) {
    if redispatching { super.keyUp(with: event) } else { webView.renderer.forwardKeyEvent(event) }
  }
  override func flagsChanged(with event: NSEvent) { webView.renderer.forwardKeyEvent(event) }
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    guard !redispatching, event.type == .keyDown, hostWindow?.firstResponder === self,
      webView.status == .live else { return super.performKeyEquivalent(with: event) }
    webView.renderer.forwardKeyEvent(event)
    return true
  }
  private func redispatch(_ event: NSEvent) {
    guard !UnhandledKeyRouting.isModifierKey(event), !UnhandledKeyRouting.typesText(event) else {
      return
    }
    redispatching = true
    defer { redispatching = false }
    if event.modifierFlags.contains(.command), hostWindow?.performKeyEquivalent(with: event) == true
    { return }
    if let menu = NSApp.mainMenu, UnhandledKeyRouting.mayOffer(event, to: menu),
      menu.performKeyEquivalent(with: event)
    { return }
    unsafe nextResponder?.keyDown(with: event)
  }
  override func resetCursorRects() { addCursorRect(bounds, cursor: Self.nsCursor(webView.cursor)) }
  private func observeCursor() {
    withObservationTracking { _ = webView.cursor } onChange: { [weak self] in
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
  func updateCursor(pointerAt point: CGPoint) {
    if bounds.contains(point) { Self.nsCursor(webView.cursor).set() }
  }
  private static func nsCursor(_ cursor: WebCursor) -> NSCursor {
    switch cursor {
    case .pointer, .wait, .help, .none: .arrow
    case .hand: .pointingHand
    case .iBeam: .iBeam
    case .crosshair: .crosshair
    case .resizeLeftRight: .resizeLeftRight
    case .resizeUpDown: .resizeUpDown
    case .notAllowed: .operationNotAllowed
    case .grab: .openHand
    case .grabbing: .closedHand
    }
  }
}
extension NSView { var hostWindow: NSWindow? { unsafe window } }
extension WebSurfaceView: NSDraggingSource {
  static let acceptedDragTypes: [NSPasteboard.PasteboardType] = [.fileURL, .URL, .string, .html]
  static func dragData(from pasteboard: NSPasteboard) -> WebDragData {
    // swiftlint:disable:next legacy_objc_type
    let files =
      pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
      as? [URL] ?? []
    return WebDragData(
      text: pasteboard.string(forType: .string), html: pasteboard.string(forType: .html),
      url: pasteboard.string(forType: .URL), paths: files.map(\.path))
  }
  private func viewPoint(_ sender: any NSDraggingInfo) -> CGPoint {
    convert(sender.draggingLocation, from: nil)
  }
  private func acceptedOperation(_ sender: any NSDraggingInfo) -> NSDragOperation {
    let (offered, page) = (sender.draggingSourceOperationMask, webView.dragOperation.dragOperation)
    return !page.isEmpty ? page.intersection(offered) : (offered.contains(.copy) ? .copy : offered)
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
  override func draggingExited(_ sender: (any NSDraggingInfo)?) { webView.renderer.dragExited() }
  override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    webView.session.supportsBrowserUI
  }
  override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    webView.renderer.performDrop(at: viewPoint(sender), modifiers: NSEvent.modifierFlags)
    return true
  }
  func beginPageDrag(_ start: WebDragStart) {
    guard let event = lastMouseDown, pageDrag == nil else {
      Logger.view.error("The page started a drag without a mouse-down to begin it from.")
      webView.renderer.dragSourceEnded(at: start.location, operation: [])
      return
    }
    guard Self.writesToPasteboard(start.data) else {
      Logger.view.notice("The page started a drag with nothing for the pasteboard; it was ended.")
      webView.renderer.dragSourceEnded(at: start.location, operation: [])
      return
    }
    pageDrag = start
    beginDraggingSession(with: [Self.draggingItem(for: start)], event: event, source: self)
  }
  static func writesToPasteboard(_ data: WebDragData) -> Bool {
    (pasteboardWriter(for: data) as? NSPasteboardItem).map { !$0.types.isEmpty } ?? true
  }
  static func draggingItem(for start: WebDragStart) -> NSDraggingItem {
    let item = NSDraggingItem(pasteboardWriter: pasteboardWriter(for: start.data))
    let image = start.image.flatMap(NSImage.init(data:))
      ?? NSImage(systemSymbolName: "doc", accessibilityDescription: "Dragged content")
      ?? NSImage(size: NSSize(width: 32, height: 32))
    item.setDraggingFrame(CGRect(origin: start.location, size: image.size), contents: image)
    return item
  }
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
  func draggingSession(
    _ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext
  ) -> NSDragOperation { pageDragOperations }
  var pageDragOperations: NSDragOperation { pageDrag?.operations.dragOperation ?? [] }
  func draggingSession(
    _ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation
  ) { pageDragEnded(at: screenPoint, operation: operation) }
  func pageDragEnded(at screenPoint: NSPoint, operation: NSDragOperation) {
    pageDrag = nil
    let point =
      hostWindow.map { convert($0.convertPoint(fromScreen: screenPoint), from: nil) } ?? .zero
    webView.renderer.dragSourceEnded(at: point, operation: WebDragOperations(operation))
  }
}
extension WebSurfaceView: NSUserInterfaceValidations {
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
  var editsPage: Bool { hostWindow?.firstResponder === self && webView.canPerformEditingCommands }
  func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
    Self.editingCommand(for: item.action) == nil || editsPage
  }
  @objc func undo(_ sender: Any?) { webView.performEditingCommand(.undo) }
  @objc func redo(_ sender: Any?) { webView.performEditingCommand(.redo) }
  @objc func cut(_ sender: Any?) { webView.performEditingCommand(.cut) }
  @objc func copy(_ sender: Any?) { webView.performEditingCommand(.copy) }
  @objc func paste(_ sender: Any?) { webView.performEditingCommand(.paste) }
  @objc func pasteAsPlainText(_ sender: Any?) { webView.performEditingCommand(.pasteAndMatchStyle) }
  @objc func delete(_ sender: Any?) { webView.performEditingCommand(.delete) }
  override func selectAll(_ sender: Any?) { webView.performEditingCommand(.selectAll) }
}
extension WebSurfaceView: TextInputSink {
  func forwardKeyEvent(_ event: NSEvent) { webView.renderer.forwardKeyEvent(event) }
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
  func cancelComposition() { webView.renderer.cancelComposition() }
}
extension WebSurfaceView: NSTextInputClient {
  func insertText(_ string: Any, replacementRange: NSRange) {
    textComposer.insertText(string, replacementRange: replacementRange)
  }
  func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
    textComposer.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
  }
  func unmarkText() { textComposer.unmarkText() }
  func hasMarkedText() -> Bool { textComposer.hasMarkedText }
  func markedRange() -> NSRange { textComposer.markedRange }
  func selectedRange() -> NSRange { webView.selectedRange }
  func validAttributesForMarkedText() -> [NSAttributedString.Key] {
    TextInputComposer.validAttributesForMarkedText
  }
  func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?)
    -> NSAttributedString?
  { range == webView.selectedRange ? NSAttributedString(string: webView.selectedText) : nil }
  func characterIndex(for point: NSPoint) -> Int { NSNotFound }
  func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
    guard let window = hostWindow else { return .zero }
    let rects = webView.compositionCharacterRects
    let local = rects.isEmpty ? CGRect(x: 0, y: bounds.height, width: 0, height: 0)
      : rects[min(max(0, range.location == NSNotFound ? 0 : range.location), rects.count - 1)]
    return window.convertToScreen(convert(local, to: nil))
  }
  override func doCommand(by selector: Selector) {}
}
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
    (spinner.style, spinner.controlSize) = (.spinning, .regular)
    spinner.setAccessibilityLabel("Starting Chromium…")
    symbol.image = NSImage(
      systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)?
      .withSymbolConfiguration(.init(pointSize: 32, weight: .regular))
    symbol.contentTintColor = .secondaryLabelColor
    symbol.setAccessibilityElement(false)
    (title.alignment, detail.textColor, detail.isSelectable, detail.alignment) = (
      .center, .secondaryLabelColor, true, .center)
    (scroller.documentView, scroller.drawsBackground, scroller.hasVerticalScroller,
      scroller.autohidesScrollers) = (detail, false, true, true)
    (retry.bezelStyle, retry.bezelColor, retry.target, retry.action) = (
      .rounded, .controlAccentColor, self, #selector(reload))
    retry.setAccessibilityIdentifier("weblayer.reload")
    for control in [spinner, symbol, title, scroller, retry] as [NSView] { addSubview(control) }
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
  func refresh() {
    let failed: Bool
    if case .unavailable(let error) = webView.status {
      failed = true
      detail.stringValue = error.localizedDescription
      scroller.contentView.scroll(to: .zero)
    } else { failed = false }
    setAccessibilityIdentifier(failed ? "weblayer.unavailable" : "weblayer.starting")
    (title.stringValue, title.font, title.textColor) = (
      failed ? "This page stopped" : "Starting Chromium…",
      .preferredFont(forTextStyle: failed ? .title2 : .body),
      failed ? .labelColor : .secondaryLabelColor)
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
    if hostWindow != nil && !spinner.isHidden { spinner.startAnimation(nil) } else {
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
    func textHeight(_ field: NSTextField, _ width: CGFloat) -> CGFloat {
      ceil(
        field.cell?.cellSize(forBounds: CGRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude))
          .height ?? 0)
    }
    let width = max(1, min(460, bounds.width - 24))
    let (labelHeight, leading, failed) = (textHeight(title, width), floor((bounds.width - width) / 2), !retry.isHidden)
    let (iconSize, buttonHeight): (CGFloat, CGFloat) = (failed ? 40 : 24, ceil(retry.intrinsicContentSize.height))
    let chrome = iconSize + 8 + labelHeight + (failed ? 24 + buttonHeight : 0)
    let visible = min(failed ? textHeight(detail, width) : 0, max(0, bounds.height - chrome - 16))
    let top = floor((bounds.height - chrome - visible) / 2)
    let icon: NSView = failed ? symbol : spinner
    icon.frame = CGRect(x: floor((bounds.width - iconSize) / 2), y: top, width: iconSize, height: iconSize)
    title.frame = CGRect(x: leading, y: icon.frame.maxY + 8, width: width, height: labelHeight)
    guard failed else { return }
    scroller.frame = CGRect(x: leading, y: title.frame.maxY + 8, width: width, height: visible)
    let textWidth = max(1, scroller.contentSize.width)
    detail.frame = CGRect(x: 0, y: 0, width: textWidth, height: textHeight(detail, textWidth))
    retry.frame = CGRect(
      x: floor((bounds.width - 96) / 2), y: scroller.frame.maxY + 16, width: 96, height: buttonHeight)
  }
}
/// Owns the compositing layer tree for a `WebView` in remote-layer or IOSurface mode.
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
  var remoteLayerClassName = "CALayerHost"
  /// Whether this macOS still provides the private `CALayerHost` class used by remote-layer mode.
  public static var isRemoteLayerSupported: Bool {
    (NSClassFromString("CALayerHost") as? CALayer.Type)?
      .instancesRespond(to: NSSelectorFromString("setContextId:")) ?? false
  }
  init() {
    (rootLayer.isGeometryFlipped, rootLayer.masksToBounds, rootLayer.backgroundColor) = (
      true, true, NSColor.white.cgColor)
    for layer in [pageLayer, popupLayer] {
      (layer.anchorPoint, layer.contentsGravity, layer.isHidden) = (.zero, .resize, true)
      rootLayer.addSublayer(layer)
    }
  }
  var isShowable: Bool { mode != nil && rootLayer.superlayer != nil && !rootLayer.bounds.isEmpty }
  var stateText: String {
    "mode:\(mode?.rawValue ?? "none"),in_view:\(rootLayer.superlayer == nil ? 0 : 1)"
      + ",size:\(Int(rootLayer.bounds.width))x\(Int(rootLayer.bounds.height))"
  }
  private func withoutActions<T>(_ body: () -> T) -> T {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    return body()
  }
  func layout(bounds: CGRect) {
    withoutActions {
      rootLayer.frame = bounds
      remoteLayer?.frame = CGRect(origin: .zero, size: bounds.size)
    }
  }
  func attachRemoteContext(_ contextID: UInt32) throws(WebLayerError) {
    guard let layerClass = NSClassFromString(remoteLayerClassName) as? CALayer.Type,
      layerClass.instancesRespond(to: NSSelectorFromString("setContextId:"))
    else { throw .renderingUnavailable("CALayerHost is not available on this macOS version.") }
    withoutActions {
      remoteLayer?.removeFromSuperlayer()
      let layer = layerClass.init()
      layer.setValue(contextID, forKey: "contextId")
      (layer.anchorPoint, layer.frame) = (.zero, CGRect(origin: .zero, size: rootLayer.bounds.size))
      rootLayer.addSublayer(layer)
      remoteLayer = layer
      (pageLayer.isHidden, popupLayer.isHidden) = (true, true)
    }
    mode = .remoteLayer
  }
  func present(_ frame: SurfaceFrame) -> [UInt32] {
    var released: [UInt32] = []
    let (width, height) = (frame.pixelSize.width / frame.scale, frame.pixelSize.height / frame.scale)
    let size = width.isFinite && height.isFinite ? CGSize(width: width, height: height) : .zero
    withoutActions {
      let isPopup = frame.layer == .popup
      let currentID = isPopup ? popupSurfaceID : pageSurfaceID
      if currentID != 0, currentID != frame.surfaceID { released.append(currentID) }
      if isPopup {
        popupSurfaceID = frame.surfaceID
        popupOrigin =
          frame.popupOrigin.x.isFinite && frame.popupOrigin.y.isFinite ? frame.popupOrigin : .zero
        popupVisible = frame.popupVisible
        (popupLayer.contents, popupLayer.frame, popupLayer.isHidden) = (
          frame.surface, CGRect(origin: popupOrigin, size: size), !popupVisible)
      } else {
        pageSurfaceID = frame.surfaceID
        (pageLayer.contents, pageLayer.frame, pageLayer.isHidden) = (
          frame.surface, CGRect(origin: .zero, size: size), false)
      }
    }
    mode = .ioSurface
    return released
  }
  func setPopupVisible(_ visible: Bool) -> UInt32? {
    popupVisible = visible
    return withoutActions {
      popupLayer.isHidden = !visible
      guard !visible else { return nil }
      popupLayer.contents = nil
      defer { popupSurfaceID = 0 }
      return popupSurfaceID != 0 ? popupSurfaceID : nil
    }
  }
  func reset() {
    withoutActions {
      remoteLayer?.removeFromSuperlayer()
      remoteLayer = nil
      for layer in [pageLayer, popupLayer] { (layer.contents, layer.isHidden) = (nil, true) }
    }
    (pageSurfaceID, popupSurfaceID, popupVisible, mode) = (0, 0, false, nil)
  }
}
struct SurfaceFrame {
  let surface: IOSurfaceRef
  let surfaceID: UInt32
  let layer: OWLLayer
  let pixelSize: CGSize
  let scale: Double
  let popupOrigin: CGPoint
  let popupVisible: Bool
}
