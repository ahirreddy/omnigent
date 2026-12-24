internal import CoreGraphics
internal import OmnigentPlatform

#if os(macOS)
  internal import AppKit
#else
  internal import UIKit
#endif

/// Gestures stay in view points until a mark is recorded in the page's CSS pixels.
final class BrowserDrawLayer: BrowserToolLayer {
  private let canvas: BrowserDesignCanvas
  private lazy var dock = BrowserDrawDock(tools: tools) { [weak self] in self?.send() }
  private var draft: BrowserTextField?
  private var origin = CGPoint.zero
  private var following: Task<Void, Never>?

  override init(model: BrowserTabModel) {
    canvas = BrowserDesignCanvas(tools: model.designTools)
    super.init(model: model)
    addSubview(canvas)
    addSubview(dock)
    input.handlers = BrowserDesignInputHandlers(
      press: { [weak self] in self?.begin(at: $0) },
      drag: { [weak self] point in
        guard let self else { return }
        tools.continueMark(to: pagePoint(point))
      },
      release: { [weak self] point in
        guard let self else { return }
        tools.endMark(at: pagePoint(point))
      },
      escape: { [weak self] in self?.cancel() },
      scrolled: { [tools] in Task { await tools.refreshViewport() } },
      undo: tools.undo, previousTool: tools.switchToPreviousShape)
    state.observe { [weak self] in
      guard let self else { return }
      #if os(macOS)
        let scrolls = false
      #else
        let scrolls = true
      #endif
      input.configure(model: model, aims: !tools.isPreparing, scrolls: scrolls, draws: true)
      if tools.isPreparing { removeDraft() }
      colorDraft()
    }
    attachmentDidChange = { [weak self] attached in self?.follow(attached) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  /// Read the viewport only while Draw is attached. Engines can scroll without an input event.
  private func follow(_ attached: Bool) {
    following?.cancel()
    guard attached else { return }
    following = Task { [tools] in
      while !Task.isCancelled, tools.tool == .draw {
        await tools.refreshViewport()
        do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
      }
    }
  }

  private func pagePoint(_ point: CGPoint) -> CGPoint {
    tools.pagePoint(point, viewWidth: bounds.width)
  }

  private func begin(at point: CGPoint) {
    commit()
    guard !tools.isPreparing else { return }
    if tools.shape != .text {
      tools.beginMark(at: pagePoint(point))
      return
    }
    origin = point
    let field = BrowserTextField("Type, then Return", identifier: "browser.design.textMark")
    draft = field
    field.font = .systemFont(ofSize: 15, weight: .semibold)
    field.submit = { [weak self] in self?.commit() }
    field.cancel = { [weak self] in self?.cancel() }
    field.commandSubmit = { [weak self] in self?.send() }
    field.focusChanged = { [weak self, weak field] focused in
      if !focused && self?.draft === field { self?.commit(returnFocus: false) }
    }
    addSubview(field)
    positionDraft()
    colorDraft()
    #if os(macOS)
      window?.makeFirstResponder(field)
    #else
      field.becomeFirstResponder()
    #endif
  }

  private func colorDraft() {
    let color = tools.colors[.text] ?? .red
    #if os(macOS)
      draft?.textColor = NSColor(cgColor: color.cgColor)
    #else
      draft?.textColor = UIColor(cgColor: color.cgColor)
    #endif
  }

  private func positionDraft() {
    #if os(macOS)
      let height: CGFloat = 26
    #else
      let height: CGFloat = 44
    #endif
    let width = min(220, bounds.width)
    draft?.frame = CGRect(
      x: min(origin.x, bounds.width - width), y: max(0, min(bounds.height - height, origin.y - 12)),
      width: width, height: height)
  }

  private func removeDraft(returnFocus: Bool = false) {
    guard let field = draft else { return }
    draft = nil
    field.focusChanged = nil
    field.removeFromSuperview()
    guard returnFocus else { return }
    #if os(macOS)
      window?.makeFirstResponder(input)
    #else
      input.becomeFirstResponder()
    #endif
  }

  private func commit(returnFocus: Bool = true) {
    guard let draft else { return }
    tools.addText(draft.value, at: pagePoint(origin))
    removeDraft(returnFocus: returnFocus)
  }

  private func cancel() {
    if draft == nil { tools.close() } else { removeDraft(returnFocus: true) }
  }

  private func send() {
    commit()
    Task { [tools] in await tools.sendDrawing() }
  }

  override func arrange(in rect: CGRect) {
    input.place(in: rect)
    canvas.place(in: rect)
    let size = dock.contentSizeThatFits(width: max(0, rect.width - 24))
    #if os(macOS)
      let top: CGFloat = 12
    #else
      let top: CGFloat =
        traitCollection.horizontalSizeClass == .compact
        ? max(0, rect.height - size.height - 12) : 12
    #endif
    dock.frame = CGRect(
      x: floor(rect.midX - size.width / 2), y: top, width: size.width, height: size.height)
    positionDraft()
  }
}

/// Reuses the capture renderer so strokes align with the exported image.
final class BrowserDesignCanvas: NativeLayoutView {
  private let tools: BrowserDesignTools
  private let observation = NativeObservation()

  init(tools: BrowserDesignTools) {
    self.tools = tools
    super.init(frame: .zero)
    #if os(macOS)
      layerContentsRedrawPolicy = .duringViewResize
    #else
      isUserInteractionEnabled = false
      isOpaque = false
      contentMode = .redraw
    #endif
    observation.observe { [weak self] in
      _ = tools.marks
      _ = tools.drawing
      _ = tools.viewport
      #if os(macOS)
        self?.needsDisplay = true
      #else
        self?.setNeedsDisplay()
      #endif
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  #if os(macOS)
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  #endif

  override func draw(_ rect: CGRect) {
    #if os(macOS)
      guard let drawing = NSGraphicsContext.current?.cgContext else { return }
    #else
      guard let drawing = UIGraphicsGetCurrentContext() else { return }
    #endif
    guard bounds.width > 0 else { return }
    drawing.saveGState()
    defer { drawing.restoreGState() }
    drawing.concatenate(
      tools.shownViewport(viewWidth: bounds.width).transform(toWidth: bounds.width))
    BrowserDesignMarkDrawing.draw(tools.marks, in: drawing)
    if let mark = tools.drawing { BrowserDesignMarkDrawing.draw([mark], in: drawing) }
  }
}

/// Shape and color above a note and Send on phones, in one row on larger pages.
final class BrowserDrawDock: BrowserDesignBar {
  private let tools: BrowserDesignTools
  private let observation = NativeObservation()
  private let swatch = BrowserDesignSwatch()
  private let palette = BrowserDesignPopover()
  private let undo = BrowserButton(
    "Undo", icon: "arrow.uturn.backward", identifier: "browser.design.undo", style: .plain)
  private let note = BrowserTextField("Add a note for the agent", identifier: "browser.design.note")
  private let send = BrowserButton(
    "Send to Agent", identifier: "browser.design.send", style: .primary)
  private let close: BrowserButton
  #if os(macOS)
    private let shapes = NSSegmentedControl()
  #else
    private let shapes = UISegmentedControl()
  #endif

  init(tools: BrowserDesignTools, send perform: @escaping () -> Void) {
    self.tools = tools
    close = Self.closeButton(.draw, close: tools.close)
    super.init(frame: .zero)
    configureShapes()
    swatch.button.pressed = { [weak self] in self?.chooseColor() }
    undo.pressed = tools.undo
    undo.browserHelp("Undo the last mark")
    note.edit = { tools.note = $0 }
    note.submit = { if tools.drawingBlocked == nil { perform() } }
    note.cancel = tools.close
    send.pressed = perform
    for child in [shapes, swatch, undo, note, send, close] as [BrowserPlatformView] {
      addSubview(child)
    }
    attachmentDidChange = { [weak self] attached in if !attached { self?.palette.close() } }
    observation.observe { [weak self] in self?.apply() }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  private func configureShapes() {
    shapes.browserID("browser.design.shape")
    #if os(macOS)
      shapes.segmentCount = BrowserDesignMarkKind.allCases.count
      shapes.setAccessibilityLabel("Shape")
      shapes.target = self
      shapes.action = #selector(selectShape)
    #else
      shapes.accessibilityLabel = "Shape"
      shapes.addTarget(self, action: #selector(selectShape), for: .valueChanged)
    #endif
    for (index, kind) in BrowserDesignMarkKind.allCases.enumerated() {
      #if os(macOS)
        shapes.setImage(
          NSImage(systemSymbolName: kind.systemImage, accessibilityDescription: kind.title),
          forSegment: index)
        shapes.setToolTip(kind.title, forSegment: index)
      #else
        let icon = UIImage(systemName: kind.systemImage)
        icon?.accessibilityLabel = kind.title
        shapes.insertSegment(with: icon, at: index, animated: false)
      #endif
    }
  }

  @objc private func selectShape() {
    #if os(macOS)
      let index = shapes.selectedSegment
    #else
      let index = shapes.selectedSegmentIndex
    #endif
    let options = BrowserDesignMarkKind.allCases
    if options.indices.contains(index) { tools.shape = options[index] }
  }

  private func chooseColor() {
    if palette.isPresented {
      palette.close()
      return
    }
    let colors = BrowserDesignPalette(selection: tools.color) { [weak self] color in
      self?.tools.color = color
      self?.palette.close()
    }
    palette.present(
      colors, from: swatch, anchor: swatch.bounds, size: colors.intrinsicContentSize, above: compact
    )
  }

  private func apply() {
    let index = BrowserDesignMarkKind.allCases.firstIndex(of: tools.shape) ?? 0
    #if os(macOS)
      shapes.selectedSegment = index
    #else
      shapes.selectedSegmentIndex = index
    #endif
    swatch.show(tools.color, label: "Color for \(tools.shape.title): \(tools.color.title)")
    undo.isEnabled = tools.undoBlocked == nil
    note.value = tools.note
    note.isEnabled = !tools.isPreparing
    send.setLabel(tools.isPreparing ? "Capturing…" : "Send to Agent")
    send.isEnabled = tools.drawingBlocked == nil
    send.browserHelp(tools.drawingBlocked ?? "Send the marked-up page to the session's agent")
    requestLayout()
  }

  private var compact: Bool {
    #if os(macOS)
      bounds.width < 470
    #else
      traitCollection.horizontalSizeClass == .compact || bounds.width < 560
    #endif
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    #if os(macOS)
      let width = min(limit.width ?? 580, 580)
      return CGSize(width: width, height: width < 470 ? 82 : 42)
    #else
      let width = min(limit.width ?? 690, 690)
      let small = traitCollection.horizontalSizeClass == .compact || width < 560
      return CGSize(width: width, height: small ? 112 : 56)
    #endif
  }

  override func arrange(in rect: CGRect) {
    super.arrange(in: rect)
    let rtl = isLayoutRightToLeft
    let small = compact
    #if os(macOS)
      let side: CGFloat = 26
      let closeWidth: CGFloat = side
      let height: CGFloat = 28
      let maxShape: CGFloat = 142
    #else
      let side: CGFloat = 42
      let closeWidth: CGFloat = 50
      let height: CGFloat = 44
      let maxShape: CGFloat = 172
    #endif
    let gap: CGFloat = small ? 4 : 8
    let width = max(0, rect.width - 24)
    let shape = max(0, min(maxShape, width - side * 2 - closeWidth - gap * 3))
    let sendWidth = min(width * 0.55, max(108, ceil(send.intrinsicContentSize.width) + 6))
    var offset: CGFloat = 12
    var top: CGFloat = small ? 8 : floor((rect.height - height) / 2)
    func item(_ child: BrowserPlatformView, _ span: CGFloat) {
      child.frame = CGRect(
        x: rtl ? rect.width - offset - span : offset, y: top, width: span, height: height)
      offset += span + gap
    }
    item(shapes, shape)
    item(swatch, side)
    item(undo, side)
    if small {
      offset = rect.width - 12 - closeWidth
      item(close, closeWidth)
      offset = 12
      top = rect.height - height - 8
    }
    let reserve = small ? 0 : closeWidth + gap
    item(note, max(0, rect.width - offset - 12 - sendWidth - gap - reserve))
    item(send, sendWidth)
    if !small { item(close, closeWidth) }
  }
}

final class BrowserDesignSwatch: NativeLayoutView {
  let button = BrowserButton("", style: .plain)
  private let fill = BrowserPlatformView()
  private let ring = BrowserPlatformView()

  init() {
    super.init(frame: .zero)
    #if os(macOS)
      fill.wantsLayer = true
      ring.wantsLayer = true
    #else
      fill.isUserInteractionEnabled = false
      ring.isUserInteractionEnabled = false
    #endif
    for child in [ring, fill, button] as [BrowserPlatformView] { addSubview(child) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func show(_ color: BrowserDesignMarkColor, label: String, selected: Bool = false) {
    ring.isHidden = !selected
    #if os(macOS)
      guard let dot = fill.layer, let outline = ring.layer else { return }
      dot.borderColor = NSColor.separatorColor.cgColor
      outline.borderColor = NSColor.controlAccentColor.cgColor
      button.setAccessibilityLabel(label)
      button.setAccessibilitySelected(selected)
      button.toolTip = label
    #else
      let dot = fill.layer
      let outline = ring.layer
      dot.borderColor = UIColor.separator.cgColor
      outline.borderColor = UIColor.tintColor.cgColor
      button.accessibilityLabel = label
      button.isSelected = selected
    #endif
    dot.backgroundColor = color.cgColor
    dot.cornerRadius = 8
    dot.borderWidth = 1
    outline.cornerRadius = 12
    outline.borderWidth = 2
  }

  override func arrange(in rect: CGRect) {
    ring.frame = CGRect(x: rect.midX - 12, y: rect.midY - 12, width: 24, height: 24)
    fill.frame = ring.frame.insetBy(dx: 4, dy: 4)
    button.frame = rect
  }
}

final class BrowserDesignPalette: NativeLayoutView {
  private let row = NativeStack(.horizontal, spacing: 4, insets: ContentInsets(8), alignment: .fill)
  #if os(macOS)
    private let side: CGFloat = 26
  #else
    private let side: CGFloat = 36
  #endif

  init(selection: BrowserDesignMarkColor, choose: @escaping (BrowserDesignMarkColor) -> Void) {
    super.init(frame: .zero)
    addSubview(row)
    for color in BrowserDesignMarkColor.allCases {
      let swatch = BrowserDesignSwatch()
      swatch.show(color, label: color.title, selected: selection == color)
      swatch.button.pressed = { choose(color) }
      row.append(swatch, fixed: side)
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    CGSize(
      width: 12 + CGFloat(BrowserDesignMarkColor.allCases.count) * (side + 4), height: 16 + side)
  }
}

#if os(macOS)
  typealias BrowserDesignInputLayer = BrowserDesignInputView
#else
  typealias BrowserDesignInputLayer = BrowserDesignTouchView
#endif

/// What the tools' input layer reports, in its points from the top left.
struct BrowserDesignInputHandlers {
  var move: (CGPoint) -> Void = { _ in }
  var press: (CGPoint) -> Void = { _ in }
  var drag: (CGPoint) -> Void = { _ in }
  var release: (CGPoint) -> Void = { _ in }
  var escape: () -> Void = {}
  /// The layer scrolled the page under it.
  var scrolled: () -> Void = {}
  /// Apple Pencil's double tap where the system's setting is to switch to the eraser.
  var undo: () -> Void = {}
  /// Apple Pencil's double tap where the system's setting is to switch to the previous tool.
  var previousTool: () -> Void = {}
}

extension BrowserDesignInputLayer {
  /// Forward wheel or multi-touch scroll only where the current tool allows it.
  func configure(model: BrowserTabModel, aims: Bool, scrolls: Bool, draws: Bool = false) {
    #if os(macOS)
      scrollTarget = scrolls ? model.tab?.platformView : nil
      pageKeyboard = model.tab?.keyboardView
      let next: NSCursor = aims ? .crosshair : .arrow
      if cursor != next {
        cursor = next
        window?.invalidateCursorRects(for: self)
      }
    #else
      self.scrolls = scrolls
      self.draws = draws
      page = model.tab?.platformView
      applyTouchTypes()
    #endif
  }

  func releaseFocus() {
    #if os(macOS)
      handBackKeys()
    #else
      if isFirstResponder { resignFirstResponder() }
    #endif
  }
}

#if os(macOS)
  /// The input layer's view: tracks the pointer, swallows the page's keys and context menu.
  final class BrowserDesignInputView: NSView {
    var handlers = BrowserDesignInputHandlers()
    var cursor = NSCursor.crosshair
    weak var scrollTarget: NSView?
    weak var pageKeyboard: NSView?
    private var tracking: NSTrackingArea?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      // The tool takes the keys from the page as it opens.
      window?.makeFirstResponder(self)
    }

    /// Gives the keys back to the page if the layer held them as it goes.
    func handBackKeys() {
      guard let window, window.firstResponder === self else { return }
      window.makeFirstResponder(pageKeyboard)
    }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let tracking { removeTrackingArea(tracking) }
      let area = NSTrackingArea(
        rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect, .cursorUpdate],
        owner: self)
      addTrackingArea(area)
      tracking = area
    }

    override func resetCursorRects() {
      addCursorRect(bounds, cursor: cursor)
    }

    override func cursorUpdate(with event: NSEvent) {
      cursor.set()
    }

    override func mouseMoved(with event: NSEvent) {
      handlers.move(point(of: event))
    }

    override func mouseDown(with event: NSEvent) {
      window?.makeFirstResponder(self)
      handlers.press(point(of: event))
    }

    override func mouseDragged(with event: NSEvent) {
      handlers.drag(point(of: event))
    }

    override func mouseUp(with event: NSEvent) {
      handlers.release(point(of: event))
    }

    override func rightMouseDown(with event: NSEvent) {}

    override func otherMouseDown(with event: NSEvent) {}

    override func menu(for event: NSEvent) -> NSMenu? { nil }

    override func scrollWheel(with event: NSEvent) {
      guard let scrollTarget else { return }
      scrollTarget.scrollWheel(with: event)
      handlers.move(point(of: event))
    }

    override func keyDown(with event: NSEvent) {
      // Escape leaves the tool; other keys stop here rather than reach the page.
      if event.keyCode == Self.escapeKeyCode { handlers.escape() }
    }

    override func cancelOperation(_ sender: Any?) {
      handlers.escape()
    }

    private static let escapeKeyCode: UInt16 = 53

    private func point(of event: NSEvent) -> CGPoint {
      convert(event.locationInWindow, from: nil)
    }
  }
#endif

#if os(iOS)
  /// The touch layer's view: its gestures, Apple Pencil's double tap and the keyboard's Escape.
  final class BrowserDesignTouchView: UIView, UIPencilInteractionDelegate {
    var handlers = BrowserDesignInputHandlers()
    var scrolls = false
    var draws = false
    weak var page: UIView?
    private let tapRecognizer = UITapGestureRecognizer()
    private let aimRecognizer = UIPanGestureRecognizer()
    private let scrollRecognizer = UIPanGestureRecognizer()
    private let hoverRecognizer = UIHoverGestureRecognizer()
    private var lastAim: CGPoint?

    override init(frame: CGRect) {
      super.init(frame: frame)
      backgroundColor = .clear
      isMultipleTouchEnabled = true
      tapRecognizer.addTarget(self, action: #selector(tapped(_:)))
      aimRecognizer.addTarget(self, action: #selector(aimed(_:)))
      aimRecognizer.maximumNumberOfTouches = 1
      scrollRecognizer.addTarget(self, action: #selector(scrolled(_:)))
      scrollRecognizer.allowedScrollTypesMask = .all
      hoverRecognizer.addTarget(self, action: #selector(hovered(_:)))
      for recognizer in [tapRecognizer, aimRecognizer, scrollRecognizer, hoverRecognizer] {
        addGestureRecognizer(recognizer)
      }
      addInteraction(UIPencilInteraction(delegate: self))
    }

    required init?(coder: NSCoder) { nil }

    override var canBecomeFirstResponder: Bool { true }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      // The tool takes a keyboard's keys from the page as it opens.
      if window != nil { becomeFirstResponder() }
    }

    /// Fingers scroll and only Apple Pencil draws, where the system prefers it for drawing.
    var pencilOnly: Bool { draws && UIPencilInteraction.prefersPencilOnlyDrawing }

    func applyTouchTypes() {
      aimRecognizer.allowedTouchTypes = Self.types(
        pencilOnly ? [.pencil] : [.direct, .pencil, .indirectPointer])
      scrollRecognizer.allowedTouchTypes = Self.types(
        pencilOnly ? [.direct] : [.direct, .indirectPointer])
      scrollRecognizer.minimumNumberOfTouches = pencilOnly ? 1 : 2
      scrollRecognizer.isEnabled = scrolls || pencilOnly
    }

    // swiftlint:disable legacy_objc_type
    /// Touch types as a recognizer takes them: UIKit's API is numbers.
    private static func types(_ kinds: [UITouch.TouchType]) -> [NSNumber] {
      kinds.map { NSNumber(value: $0.rawValue) }
    }
    // swiftlint:enable legacy_objc_type

    // MARK: Gestures

    @objc private func tapped(_ recognizer: UITapGestureRecognizer) {
      guard recognizer.state == .ended else { return }
      tap(at: recognizer.location(in: self))
    }

    @objc private func aimed(_ recognizer: UIPanGestureRecognizer) {
      let point = recognizer.location(in: self)
      let start = CGPoint(
        x: point.x - recognizer.translation(in: self).x,
        y: point.y - recognizer.translation(in: self).y)
      aim(recognizer.state, at: recognizer.state == .began ? start : point)
    }

    @objc private func scrolled(_ recognizer: UIPanGestureRecognizer) {
      let delta = recognizer.translation(in: self)
      recognizer.setTranslation(.zero, in: self)
      scroll(by: delta, at: recognizer.location(in: self))
    }

    @objc private func hovered(_ recognizer: UIHoverGestureRecognizer) {
      guard recognizer.state == .began || recognizer.state == .changed else { return }
      handlers.move(recognizer.location(in: self))
    }

    /// A tap at `point`: Annotate picks there, Draw places a text mark there.
    func tap(at point: CGPoint) {
      handlers.press(point)
      handlers.release(point)
    }

    /// One finger or Pencil at `point` in `phase`: Draw draws, from where it started; Annotate
    /// outlines what is under it and picks where it lifts.
    func aim(_ phase: UIGestureRecognizer.State, at point: CGPoint) {
      switch (phase, draws) {
      case (.began, true): handlers.press(point)
      case (.changed, true): handlers.drag(point)
      case (.ended, true): handlers.release(point)
      case (.cancelled, true), (.failed, true): handlers.release(lastAim ?? point)
      case (.began, false), (.changed, false): handlers.move(point)
      case (.ended, false): handlers.press(point)
      default: break
      }
      lastAim = phase == .began || phase == .changed ? point : nil
    }

    /// Moves the page by `delta`, as its own scrolling would, within its content.
    func scroll(by delta: CGPoint, at point: CGPoint) {
      guard let scrollView = pageScrollView else { return }
      let inset = scrollView.adjustedContentInset
      let maxX = scrollView.contentSize.width - scrollView.bounds.width + inset.right
      let maxY = scrollView.contentSize.height - scrollView.bounds.height + inset.bottom
      let offset = CGPoint(
        x: min(max(scrollView.contentOffset.x - delta.x, -inset.left), max(maxX, -inset.left)),
        y: min(max(scrollView.contentOffset.y - delta.y, -inset.top), max(maxY, -inset.top)))
      scrollView.setContentOffset(offset, animated: false)
      handlers.scrolled()
      if !draws { handlers.move(point) }
    }

    /// The page view's scroll view: the page's own, or its first.
    var pageScrollView: UIScrollView? {
      guard let page else { return nil }
      if let scrollView = page as? UIScrollView { return scrollView }
      return page.subviews.lazy.compactMap { $0 as? UIScrollView }.first
    }

    // MARK: Apple Pencil and the keyboard

    func pencilInteraction(
      _ interaction: UIPencilInteraction, didReceiveTap _: UIPencilInteraction.Tap
    ) {
      pencilDoubleTap(UIPencilInteraction.preferredTapAction)
    }

    /// Pencil's double tap, as the system's setting asks: the eraser's undoes the last mark, and
    /// the previous tool's switches shapes back.
    func pencilDoubleTap(_ action: UIPencilPreferredAction) {
      switch action {
      case .switchEraser: handlers.undo()
      case .switchPrevious: handlers.previousTool()
      default: break
      }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
      guard presses.contains(where: { $0.key?.keyCode == .keyboardEscape }) else {
        super.pressesBegan(presses, with: event)
        return
      }
      handlers.escape()
    }
  }
#endif
