internal import CoreGraphics
internal import OmnigentPlatform
#if os(macOS)
  internal import AppKit
#else
  internal import UIKit
#endif
final class BrowserDrawLayer: BrowserToolLayer {
  private let canvas: BrowserDesignCanvas
  private lazy var dock = BrowserDrawDock(tools: tools) { [weak self] in self?.send() }
  fileprivate var draft: NativeTextField?
  private var origin = CGPoint.zero, following: Task<Void, Never>?
  override init(model: BrowserTabModel) {
    canvas = BrowserDesignCanvas(tools: model.designTools)
    super.init(model: model)
    addSubviews([canvas, dock])
    input.handlers = BrowserDesignInputHandlers(press: { [weak self] in self?.begin(at: $0) }, drag: { [weak self] in if let self { tools.continueMark(to: pagePoint($0)) } }, release: { [weak self] in if let self { tools.endMark(at: pagePoint($0)) } }, escape: { [weak self] in self?.cancel() }, scrolled: { [tools] in Task { await tools.refreshViewport() } }, undo: tools.undo, previousTool: tools.switchToPreviousShape)
    state.observe { [weak self] in
      guard let self else { return }
      input.configure(model: model, aims: !tools.isPreparing, scrolls: browserValue(mac: false, touch: true), draws: true)
      if tools.isPreparing { removeDraft() }
      colorDraft()
    }
    attachmentDidChange = { [weak self] in self?.follow($0) }
  }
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
  private func pagePoint(_ point: CGPoint) -> CGPoint { tools.pagePoint(point, viewWidth: bounds.width) }
  private func begin(at point: CGPoint) {
    commit()
    guard !tools.isPreparing else { return }
    if tools.shape != .text {
      tools.beginMark(at: pagePoint(point))
      return
    }
    let field = NativeTextField("Type, then Return", id: "browser.design.textMark", verbatim: false)
    (origin, draft, field.font, field.submitted, field.escaped) = (point, field, .systemFont(ofSize: 15, weight: .semibold), { [weak self] in self?.commit() }, { [weak self] in self?.cancel() })
    field.ended = { [weak self, weak field] in if self?.draft === field { self?.commit(returnFocus: false) } }
    addSubview(field)
    positionDraft()
    colorDraft()
    field.focus()
  }
  private func colorDraft() { draft?.textField.textColor = NativeColor(cgColor: (tools.colors[.text] ?? .red).cgColor) }
  private func positionDraft() {
    let (height, width): (CGFloat, CGFloat) = (browserValue(mac: 26, touch: 44), min(220, bounds.width))
    draft?.place(x: min(origin.x, bounds.width - width), y: max(0, min(bounds.height - height, origin.y - 12)), width: width, height: height)
  }
  private func removeDraft(returnFocus: Bool = false) {
    guard let field = draft else { return }
    (draft, field.ended) = (nil, nil)
    field.removeFromSuperview()
    if returnFocus { input.focusKeyboard() }
  }
  private func commit(returnFocus: Bool = true) {
    guard let draft else { return }
    tools.addText(draft.value, at: pagePoint(origin))
    removeDraft(returnFocus: returnFocus)
  }
  private func cancel() { if draft == nil { tools.close() } else { removeDraft(returnFocus: true) } }
  fileprivate func send() {
    commit()
    Task { [tools] in await tools.sendDrawing() }
  }
  override func arrange(in rect: CGRect) {
    input.place(in: rect)
    canvas.place(in: rect)
    placeCentered(dock, in: rect, inset: 24) { isCompactWidth ? max(0, rect.height - $0.height - 12) : 12 }
    positionDraft()
  }
}
final class BrowserDesignCanvas: NativeLayoutView {
  private let tools: BrowserDesignTools, observation = NativeObservation()
  init(tools: BrowserDesignTools) {
    self.tools = tools
    super.init(frame: .zero)
    hitTestBehavior = .ignoreAll
    configureCanvasRedraw()
    observation.observe { [weak self] in
      _ = (tools.marks, tools.drawing, tools.viewport)
      self?.setNeedsRedraw()
    }
  }
  override func draw(_ rect: CGRect) {
    guard let drawing = currentCGContext(), bounds.width > 0 else { return }
    drawing.saveGState()
    defer { drawing.restoreGState() }
    drawing.concatenate(tools.shownViewport(viewWidth: bounds.width).transform(toWidth: bounds.width))
    BrowserDesignMarkDrawing.draw(tools.marks, in: drawing)
    if let mark = tools.drawing { BrowserDesignMarkDrawing.draw([mark], in: drawing) }
  }
}
final class BrowserDrawDock: BrowserDesignBar {
  private let tools: BrowserDesignTools, observation = NativeObservation(), shapes = NativeSegmentsBase(), swatch = BrowserDesignSwatch(), palette = NativePopover(), undo = NativeButton.plain("Undo", symbol: "arrow.uturn.backward", id: "browser.design.undo"), note = NativeTextField("Add a note for the agent", id: "browser.design.note", verbatim: false), send = NativeButton.bordered("Send to Agent", role: .primary, id: "browser.design.send"), close: NativeButton
  init(tools: BrowserDesignTools, send perform: @escaping @MainActor () -> Void) {
    (self.tools, close) = (tools, Self.closeButton(.draw, close: tools.close))
    super.init(content: nil)
    shapes.identify("browser.design.shape", label: "Shape")
    shapes.configureSymbolSegments(BrowserDesignMarkKind.allCases.map { ($0.systemImage, $0.title) }, target: self, action: #selector(selectShape))
    swatch.button.onPress = { [weak self] in
      guard let self else { return }
      let colors = BrowserDesignPalette(selection: tools.color) { [weak self] in
        self?.tools.color = $0
        self?.palette.close()
      }
      palette.toggle({ colors }, size: colors.intrinsicContentSize, from: swatch)
    }
    undo.onPress = { tools.undo() }
    send.onPress = { perform() }
    (note.escaped, note.changed, note.submitted) = (tools.close, { tools.note = $0 }, { if tools.drawingBlocked == nil { perform() } })
    undo.setHelp("Undo the last mark")
    contentView.addSubviews([shapes, swatch, undo, note, send, close])
    attachmentDidChange = { [weak self] in if !$0 { self?.palette.close(animated: false) } }
    observation.observe { [weak self] in self?.apply() }
  }
  @objc private func selectShape() {
    let options = BrowserDesignMarkKind.allCases
    if options.indices.contains(shapes.chosenSegment) { tools.shape = options[shapes.chosenSegment] }
  }
  private func apply() {
    shapes.chosenSegment = BrowserDesignMarkKind.allCases.firstIndex(of: tools.shape) ?? 0
    swatch.show(tools.color, label: "Color for \(tools.shape.title): \(tools.color.title)")
    (undo.isEnabled, note.value, note.isEnabled, send.isEnabled) = (tools.undoBlocked == nil, tools.note, !tools.isPreparing, tools.drawingBlocked == nil)
    send.setTitle(tools.isPreparing ? "Capturing…" : "Send to Agent")
    send.setHelp(tools.drawingBlocked ?? "Send the marked-up page to the session's agent")
    requestLayout()
  }
  private var compact: Bool { isCompactWidth || bounds.width < browserValue(mac: 470, touch: 560) }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let maxWidth: CGFloat = browserValue(mac: 580, touch: 690)
    let width = min(limit.width ?? maxWidth, maxWidth)
    return CGSize(width: width, height: (isCompactWidth || width < browserValue(mac: 470, touch: 560)) ? browserValue(mac: 82, touch: 112) : browserValue(mac: 42, touch: 56))
  }
  override func arrange(in rect: CGRect) {
    super.arrange(in: rect)
    let small = compact
    let (side, closeWidth): (CGFloat, CGFloat) = (browserValue(mac: 26, touch: 42), browserValue(mac: 26, touch: 50))
    let (height, gap): (CGFloat, CGFloat) = (browserValue(mac: 28, touch: 44), small ? 4 : 8)
    let width = max(0, rect.width - 24)
    let shape = max(0, min(browserValue(mac: 142, touch: 172), width - side * 2 - closeWidth - gap * 3))
    let sendWidth = min(width * 0.55, max(108, ceil(send.intrinsicContentSize.width) + 6))
    var (offset, top): (CGFloat, CGFloat) = (12, small ? 8 : floor((rect.height - height) / 2))
    func item(_ child: NativeView, _ span: CGFloat) {
      child.place(x: leadingX(in: rect, offset: offset, width: span), y: top, width: span, height: height)
      offset += span + gap
    }
    item(shapes, shape)
    item(swatch, side)
    item(undo, side)
    if small {
      offset = rect.width - 12 - closeWidth
      item(close, closeWidth)
      (offset, top) = (12, rect.height - height - 8)
    }
    item(note, max(0, rect.width - offset - 12 - sendWidth - gap - (small ? 0 : closeWidth + gap)))
    item(send, sendWidth)
    if !small { item(close, closeWidth) }
  }
}
final class BrowserDesignSwatch: NativeLayoutView {
  let button = NativeButton.plain("")
  private let fill = NativeView(), ring = NativeView()
  init() {
    super.init(frame: .zero)
    fill.setInteractionEnabled(false)
    ring.setInteractionEnabled(false)
    addSubviews([ring, fill, button])
  }
  func show(_ color: BrowserDesignMarkColor, label: String, selected: Bool = false) {
    ring.isHidden = !selected
    fill.setSurface(background: NativeColor(cgColor: color.cgColor), border: .separator, borderWidth: 1, cornerRadius: 8)
    ring.setSurface(border: .controlAccent, borderWidth: 2, cornerRadius: 12)
    button.configureAccessibility(label: label, selected: selected)
    button.setToolTip(label)
  }
  override func arrange(in rect: CGRect) {
    ring.place(x: rect.midX - 12, y: rect.midY - 12, width: 24, height: 24)
    fill.place(in: ring.frame.insetBy(dx: 4, dy: 4))
    button.place(in: rect)
  }
}
final class BrowserDesignPalette: NativeLayoutView {
  private let row = NativeStack(.horizontal, spacing: 4, insets: ContentInsets(8), alignment: .fill), side: CGFloat = browserValue(mac: 26, touch: 36)
  init(selection: BrowserDesignMarkColor, choose: @escaping (BrowserDesignMarkColor) -> Void) {
    super.init(frame: .zero)
    addSubview(row)
    for color in BrowserDesignMarkColor.allCases {
      let swatch = BrowserDesignSwatch()
      swatch.show(color, label: color.title, selected: selection == color)
      swatch.button.onPress = { choose(color) }
      row.append(swatch, fixed: side)
    }
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize { CGSize(width: 12 + CGFloat(BrowserDesignMarkColor.allCases.count) * (side + 4), height: 16 + side) }
}
struct BrowserDesignInputHandlers {
  var move: (CGPoint) -> Void = { _ in }, press: (CGPoint) -> Void = { _ in }, drag: (CGPoint) -> Void = { _ in }, release: (CGPoint) -> Void = { _ in }
  var escape: () -> Void = {}, scrolled: () -> Void = {}, undo: () -> Void = {}, previousTool: () -> Void = {}
}
#if os(macOS)
  extension BrowserDrawLayer {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
      if draft != nil, event.charactersIgnoringModifiers == "\r", event.modifierFlags.intersection([.command, .option, .shift, .control]) == .command {
        send()
        return true
      }
      return super.performKeyEquivalent(with: event)
    }
  }
  typealias BrowserDesignInputLayer = BrowserDesignInputView
  final class BrowserDesignInputView: NSView {
    var handlers = BrowserDesignInputHandlers(), cursor = NSCursor.crosshair
    weak var scrollTarget, pageKeyboard: NSView?
    private var tracking: NSTrackingArea?
    nonisolated override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    func configure(model: BrowserTabModel, aims: Bool, scrolls: Bool, draws: Bool = false) {
      (scrollTarget, pageKeyboard) = (scrolls ? model.tab?.platformView : nil, model.tab?.keyboardView)
      let next: NSCursor = aims ? .crosshair : .arrow
      if cursor != next {
        cursor = next
        window?.invalidateCursorRects(for: self)
      }
    }
    func releaseFocus() { if let window, window.firstResponder === self { window.makeFirstResponder(pageKeyboard) } }
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      window?.makeFirstResponder(self)
    }
    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let tracking { removeTrackingArea(tracking) }
      let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect, .cursorUpdate], owner: self)
      addTrackingArea(area)
      tracking = area
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: cursor) }
    override func cursorUpdate(with event: NSEvent) { cursor.set() }
    override func mouseMoved(with event: NSEvent) { handlers.move(point(of: event)) }
    override func mouseDown(with event: NSEvent) {
      window?.makeFirstResponder(self)
      handlers.press(point(of: event))
    }
    override func mouseDragged(with event: NSEvent) { handlers.drag(point(of: event)) }
    override func mouseUp(with event: NSEvent) { handlers.release(point(of: event)) }
    override func rightMouseDown(with event: NSEvent) {}
    override func otherMouseDown(with event: NSEvent) {}
    override func menu(for event: NSEvent) -> NSMenu? { nil }
    override func scrollWheel(with event: NSEvent) {
      guard let scrollTarget else { return }
      scrollTarget.scrollWheel(with: event)
      handlers.move(point(of: event))
    }
    override func keyDown(with event: NSEvent) { if event.keyCode == 53 { handlers.escape() } }
    override func cancelOperation(_ sender: Any?) { handlers.escape() }
    private func point(of event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }
  }
#else
  extension BrowserDrawLayer {
    override var keyCommands: [UIKeyCommand] {
      let base = super.keyCommands ?? []
      return draft == nil ? base : [UIKeyCommand(input: "\r", modifierFlags: .command, action: #selector(sendFromKey))] + base
    }
    @objc private func sendFromKey() { send() }
  }
  typealias BrowserDesignInputLayer = BrowserDesignTouchView
  final class BrowserDesignTouchView: UIView, UIPencilInteractionDelegate {
    var handlers = BrowserDesignInputHandlers(), scrolls = false, draws = false
    weak var page: UIView?
    private let tapRecognizer = UITapGestureRecognizer(), aimRecognizer = UIPanGestureRecognizer(), scrollRecognizer = UIPanGestureRecognizer(), hoverRecognizer = UIHoverGestureRecognizer()
    private var lastAim: CGPoint?
    override init(frame: CGRect) {
      super.init(frame: frame)
      (backgroundColor, isMultipleTouchEnabled, aimRecognizer.maximumNumberOfTouches, scrollRecognizer.allowedScrollTypesMask) = (.clear, true, 1, .all)
      [(tapRecognizer, #selector(tapped(_:))), (aimRecognizer, #selector(aimed(_:))), (scrollRecognizer, #selector(scrolled(_:))), (hoverRecognizer, #selector(hovered(_:)))].forEach {
        $0.addTarget(self, action: $1)
        addGestureRecognizer($0)
      }
      addInteraction(UIPencilInteraction(delegate: self))
    }
    required init?(coder: NSCoder) { nil }
    override var canBecomeFirstResponder: Bool { true }
    func configure(model: BrowserTabModel, aims: Bool, scrolls: Bool, draws: Bool = false) {
      (self.scrolls, self.draws, page) = (scrolls, draws, model.tab?.platformView)
      applyTouchTypes()
    }
    func releaseFocus() { if isFirstResponder { resignFirstResponder() } }
    override func didMoveToWindow() {
      super.didMoveToWindow()
      if window != nil { becomeFirstResponder() }
    }
    var pencilOnly: Bool { draws && UIPencilInteraction.prefersPencilOnlyDrawing }
    func applyTouchTypes() {
      aimRecognizer.allowedTouchTypes = Self.types(pencilOnly ? [.pencil] : [.direct, .pencil, .indirectPointer])
      scrollRecognizer.allowedTouchTypes = Self.types(pencilOnly ? [.direct] : [.direct, .indirectPointer])
      (scrollRecognizer.minimumNumberOfTouches, scrollRecognizer.isEnabled) = (pencilOnly ? 1 : 2, scrolls || pencilOnly)
    }
    // swiftlint:disable legacy_objc_type
    private static func types(_ kinds: [UITouch.TouchType]) -> [NSNumber] { kinds.map { NSNumber(value: $0.rawValue) } }
    // swiftlint:enable legacy_objc_type
    @objc private func tapped(_ recognizer: UITapGestureRecognizer) {
      guard recognizer.state == .ended else { return }
      let point = recognizer.location(in: self)
      handlers.press(point)
      handlers.release(point)
    }
    @objc private func aimed(_ recognizer: UIPanGestureRecognizer) {
      let (point, translation) = (recognizer.location(in: self), recognizer.translation(in: self))
      let target = recognizer.state == .began ? CGPoint(x: point.x - translation.x, y: point.y - translation.y) : point
      switch (recognizer.state, draws) {
      case (.began, true): handlers.press(target)
      case (.changed, true): handlers.drag(target)
      case (.ended, true): handlers.release(target)
      case (.cancelled, true), (.failed, true): handlers.release(lastAim ?? target)
      case (.began, false), (.changed, false): handlers.move(target)
      case (.ended, false): handlers.press(target)
      default: break
      }
      lastAim = recognizer.state == .began || recognizer.state == .changed ? target : nil
    }
    @objc private func scrolled(_ recognizer: UIPanGestureRecognizer) {
      let delta = recognizer.translation(in: self)
      recognizer.setTranslation(.zero, in: self)
      guard let scrollView = pageScrollView else { return }
      let inset = scrollView.adjustedContentInset
      let (maxX, maxY) = (scrollView.contentSize.width - scrollView.bounds.width + inset.right, scrollView.contentSize.height - scrollView.bounds.height + inset.bottom)
      scrollView.setContentOffset(CGPoint(x: min(max(scrollView.contentOffset.x - delta.x, -inset.left), max(maxX, -inset.left)), y: min(max(scrollView.contentOffset.y - delta.y, -inset.top), max(maxY, -inset.top))), animated: false)
      handlers.scrolled()
      if !draws { handlers.move(recognizer.location(in: self)) }
    }
    @objc private func hovered(_ recognizer: UIHoverGestureRecognizer) { if recognizer.state == .began || recognizer.state == .changed { handlers.move(recognizer.location(in: self)) } }
    var pageScrollView: UIScrollView? { page.flatMap { ($0 as? UIScrollView) ?? $0.subviews.lazy.compactMap { $0 as? UIScrollView }.first } }
    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveTap _: UIPencilInteraction.Tap) {
      switch UIPencilInteraction.preferredTapAction {
      case .switchEraser: handlers.undo()
      case .switchPrevious: handlers.previousTool()
      default: break
      }
    }
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
      if presses.contains(where: { $0.key?.keyCode == .keyboardEscape }) { handlers.escape() } else { super.pressesBegan(presses, with: event) }
    }
  }
#endif
