#if os(macOS)
  import AppKit
  import QuartzCore

  /// The table transcript's clip view: AppKit asks it to constrain every bounds change, scrolls
  /// included, so the controller measures the rows a scroll is about to show before they show,
  /// and moves the origin with the reader's row when rows above it change height.
  final class TranscriptTableClipView: NSClipView {
    var reflectsScroll = false
    weak var owner: TranscriptTableController?

    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
      let constrained = super.constrainBoundsRect(proposedBounds)
      // The scroll animator queries infinite bounds, and the scroller queries elastic stretch
      // at a finite bound. Neither moves the viewport to that bound.
      guard !reflectsScroll, proposedBounds.origin.y.isFinite, let owner else { return constrained }
      let origin = owner.clipWillMove(to: constrained.origin)
      guard origin != constrained.origin else { return constrained }
      return super.constrainBoundsRect(NSRect(origin: origin, size: constrained.size))
    }

    override func setFrameSize(_ newSize: NSSize) {
      owner?.viewportWillResize(to: newSize)
      super.setFrameSize(newSize)
      owner?.viewportResized()
    }
  }

  /// Overriding `scrollWheel` keeps responsive scrolling from bypassing gesture routing.
  /// A gesture that starts on the transcript stays there as code blocks and tables with
  /// horizontal scrollers pass under the pointer.
  final class TranscriptTableScrollView: NSScrollView, RoutedScroller {
    weak var owner: TranscriptTableController?
    /// Rows fade as they pass beneath the bars.
    let edgeMask = CAGradientLayer()

    override func reflectScrolledClipView(_ clipView: NSClipView) {
      let clip = clipView as? TranscriptTableClipView
      let wasReflecting = clip?.reflectsScroll ?? false
      clip?.reflectsScroll = true
      defer { clip?.reflectsScroll = wasReflecting }
      super.reflectScrolledClipView(clipView)
    }

    override func scrollWheel(with event: NSEvent) {
      ScrollGestureRouter.deliver(event, to: self)
    }

    var isOutermost: Bool { true }

    func accepts(_ event: NSEvent) -> Bool { true }

    func scroll(for event: NSEvent) {
      owner?.readerScrolled()
      super.scrollWheel(with: event)
    }

    /// The parent sets the viewport size. Propagating row and scroller size changes would
    /// trigger window layout during scrolling.
    override func invalidateIntrinsicContentSize() {}

    override func viewWillMove(toWindow newWindow: NSWindow?) {
      // A scroll under way paused this window's cursor rects: they come back as it goes.
      if unsafe newWindow !== window { owner?.resumeCursorRects() }
      super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      owner?.watchColumns()
    }

    override func viewWillStartLiveResize() {
      super.viewWillStartLiveResize()
      owner?.liveResizeChanged(true)
    }

    override func viewDidEndLiveResize() {
      super.viewDidEndLiveResize()
      owner?.liveResizeChanged(false)
    }

    override func tile() {
      super.tile()
      updateEdgeMask()
    }

    /// Fades the rows across the bars' insets, opaque between them.
    func updateEdgeMask() {
      let height = bounds.height
      let top = min(max(0, contentInsets.top), height / 2)
      let bottom = min(max(0, contentInsets.bottom), height / 2)
      guard height > 0, top > 0 || bottom > 0 else {
        layer?.mask = nil
        return
      }
      wantsLayer = true
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      defer { CATransaction.commit() }
      edgeMask.frame = bounds
      let clear = CGColor(gray: 0, alpha: 0)
      let opaque = CGColor(gray: 0, alpha: 1)
      edgeMask.colors = [clear, opaque, opaque, clear]
      // A layer's unit space starts at the bottom of a view that is not flipped.
      let (first, last) = isFlipped ? (top, bottom) : (bottom, top)
      edgeMask.locations = [0, first / height, 1 - last / height, 1].map {
        // swiftlint:disable:next legacy_objc_type
        NSNumber(value: Double($0))
      }
      edgeMask.startPoint = CGPoint(x: 0.5, y: 0)
      edgeMask.endPoint = CGPoint(x: 0.5, y: 1)
      if layer?.mask !== edgeMask { layer?.mask = edgeMask }
    }
  }

  /// The table: one column, no selection, and cells whose text takes the first click.
  final class TranscriptTableNSView: NSTableView, MessageTextKeyScrolling {
    weak var owner: TranscriptTableController?
    /// AppKit asks for cells at the old scroll offset while committing a page above the reader.
    var defersPrependViewport = false

    /// Resizing the table can constrain its clip view inside AppKit's height calculation.
    private(set) var isSettingFrameSize = false

    override func setFrameSize(_ newSize: NSSize) {
      let wasSettingSize = isSettingFrameSize
      isSettingFrameSize = true
      defer { isSettingFrameSize = wasSettingSize }
      super.setFrameSize(newSize)
    }

    override var visibleRect: NSRect {
      defersPrependViewport ? .zero : super.visibleRect
    }

    /// Keep scrolling by keyboard after the focused row leaves the viewport.
    private var holdsKeyboard = false

    /// Selectable text and controls in a row take a click at once, not only once a row is
    /// selected, as a table's editable cells otherwise do.
    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?)
      -> Bool
    {
      true
    }

    override var acceptsFirstResponder: Bool {
      if holdsKeyboard { return true }
      guard let window = unsafe window, window.keyViewSelectionDirection != .directSelection else {
        return false
      }
      return shownRowViews.contains { $0.containsKeyView }
    }

    override func becomeFirstResponder() -> Bool {
      guard super.becomeFirstResponder() else { return false }
      guard !holdsKeyboard, let window = unsafe window else { return true }
      let direction = window.keyViewSelectionDirection
      // AppKit puts the table in the window's key loop and keeps a separate loop per row.
      MainRunLoop.perform { [weak self] in
        MainActor.assumeIsolated {
          guard let self, let window = unsafe self.window, window.firstResponder === self else {
            return
          }
          // A form may have appeared since a manually ordered window built its last loop.
          if !window.autorecalculatesKeyViewLoop { window.recalculateKeyViewLoop() }
          if direction == .selectingPrevious {
            if let last = self.shownRowViews.last { window.selectKeyView(preceding: last.loopEnd) }
          } else if let first = self.shownRowViews.first {
            window.selectKeyView(following: first)
          }
        }
      }
      return true
    }

    override func resignFirstResponder() -> Bool {
      let resigned = super.resignFirstResponder()
      if resigned { holdsKeyboard = false }
      return resigned
    }

    /// Keys a focused row or a message's text passes on scroll the transcript.
    override func keyDown(with event: NSEvent) {
      if owner?.scrolls(for: event) == true { return }
      super.keyDown(with: event)
    }

    func scrollsForKey(_ event: NSEvent) -> Bool { owner?.scrolls(for: event) == true }

    /// A row view leaving with the keyboard in it, as a scroll by keys takes it out of view,
    /// hands the keyboard to the table, which goes on scrolling for the keys.
    override func willRemoveSubview(_ subview: NSView) {
      super.willRemoveSubview(subview)
      // AppKit declares `window` unowned(unsafe); it is only read here.
      guard let window = unsafe window, let responder = window.firstResponder as? NSView,
        responder !== self, responder.isDescendant(of: subview)
      else { return }
      holdsKeyboard = true
      if !window.makeFirstResponder(self) { holdsKeyboard = false }
    }

    // An assistive client reads the rows in order, as it reads the stack's: a group of the rows'
    // own elements, not a table of selectable rows.
    override func accessibilityRole() -> NSAccessibility.Role? { .group }

    // swiftlint:disable:next discouraged_optional_collection
    override func accessibilityChildren() -> [Any]? {
      owner?.accessibilityRows() ?? super.accessibilityChildren()
    }
  }
#endif
