import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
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
