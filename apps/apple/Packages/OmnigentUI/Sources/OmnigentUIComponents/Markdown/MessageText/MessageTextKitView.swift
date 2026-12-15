#if os(macOS)
  import AppKit

  /// A list that scrolls for the keys a read-only message text in it passes on.
  @MainActor
  protocol MessageTextKeyScrolling: AnyObject {
    /// Scrolls for `event`.
    /// - Returns: Whether it did, so the text does nothing more with it.
    func scrollsForKey(_ event: NSEvent) -> Bool
  }

  /// A message's selectable text on TextKit 2. Links show the pointing hand (``linkAt`` finds
  /// them), and copying gives plain text.
  final class MessageTextKitView: NSTextView {
    /// The link at a point in this view.
    var fileMenu: ((CGPoint) -> NSMenu?)?
    var linkAt: ((CGPoint) -> URL?)?
    /// Told when the view gives up the keyboard.
    var resigned: (() -> Void)?
    private(set) var dragSelection: TranscriptDragSelection?
    private weak var trackingSelection: TranscriptDragSelection?

    func acceptScrollSelection(_ selection: TranscriptDragSelection) {
      dragSelection = selection
    }

    override func autoscroll(with event: NSEvent) -> Bool {
      guard let trackingSelection else { return super.autoscroll(with: event) }
      return trackingSelection.autoscroll(with: event) { super.autoscroll(with: event) }
    }

    private func endDragSelection() {
      dragSelection?.clear()
      dragSelection = nil
    }

    private var pointerArea: NSTrackingArea?
    /// Where the pointer is in the window; tests give their own, the real one is far away.
    var pointerLocation: (() -> NSPoint)?
    /// Puts the hand back as each turn ends while the pointer rests on a link.
    private(set) lazy var turns = LinkHandTurns { [weak self] in self?.turnEnded() }
    /// Whether the hand is up for a link under the pointer.
    private(set) var isOverLinkNow = false {
      didSet { turns.isWatching = isOverLinkNow }
    }

    /// `omnigent:message-text-viewport full`: TextKit's viewport covers the whole text, so its
    /// fragments draw once instead of being recycled and drawn again as the transcript scrolls.
    static let viewportCoversText =
      UserDefaults.standard.string(forKey: "omnigent:message-text-viewport") == "full"

    override var visibleRect: NSRect {
      Self.viewportCoversText ? bounds : super.visibleRect
    }

    override var preparedContentRect: NSRect {
      get { Self.viewportCoversText ? bounds : super.preparedContentRect }
      set { super.preparedContentRect = newValue }
    }

    /// Copies as plain text, as a selection on the web does: of the types the text view writes,
    /// only its plain string (under its modern name or its legacy one).
    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] {
      super.writablePasteboardTypes.filter {
        $0 == .string || $0.rawValue == "NSStringPboardType"
      }
    }

    /// The plain text a copy of `range` gives: without list markers, placeholder lines or
    /// attachment characters (``NSAttributedString/messageCopyText(in:)``).
    func copiedText(in range: NSRange) -> String {
      textContentStorage?.attributedString?.messageCopyText(in: range) ?? ""
    }

    /// The selection's copied text, its ranges a line apart.
    var copiedSelection: String {
      selectedRanges.map { copiedText(in: $0.rangeValue) }.joined(separator: "\n")
    }

    override func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType])
      -> Bool
    {
      let plain = types.filter { $0 == .string || $0.rawValue == "NSStringPboardType" }
      let crossRun = dragSelection?.text
      guard !plain.isEmpty, selectedRange().length > 0 || crossRun?.isEmpty == false else {
        return false
      }
      pboard.declareTypes(plain, owner: nil)
      let text = crossRun.flatMap { $0.isEmpty ? nil : $0 } ?? copiedSelection
      return plain.allSatisfy { pboard.setString(text, forType: $0) }
    }

    override func resignFirstResponder() -> Bool {
      let resigned = super.resignFirstResponder()
      // One selection in the transcript at a time: a click elsewhere ends this one.
      let selected = selectedRange()
      if resigned, selected.length > 0 {
        setSelectedRange(NSRange(location: selected.location, length: 0))
      }
      if resigned {
        endDragSelection()
        self.resigned?()
      }
      return resigned
    }

    /// With nothing selected, a right click opens the message's own menu, as beside the text.
    override func menu(for event: NSEvent) -> NSMenu? {
      if let menu = fileMenu?(convert(event.locationInWindow, from: nil)) { return menu }
      return selectedRange().length > 0 ? super.menu(for: event) : nil
    }

    override func rightMouseDown(with event: NSEvent) {
      if let menu = fileMenu?(convert(event.locationInWindow, from: nil)) {
        NSMenu.popUpContextMenu(menu, with: event, for: self)
        return
      }
      guard selectedRange().length > 0 else {
        // AppKit declares `nextResponder` unowned(unsafe); it is only messaged here.
        unsafe nextResponder?.rightMouseDown(with: event)
        return
      }
      super.rightMouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
      if !(event.modifierFlags.contains(.command) && event.charactersIgnoringModifiers == "c") {
        endDragSelection()
      }
      // In a list that scrolls for them, a read-only text's arrows, Page Up and Down and Space
      // scroll the list, as a reader of a page expects; Shift-arrows still select.
      if !isEditable, let list = enclosingKeyScroller, list.scrollsForKey(event) { return }
      super.keyDown(with: event)
    }

    /// The nearest view around this one that scrolls for keys.
    private var enclosingKeyScroller: (any MessageTextKeyScrolling)? {
      // AppKit declares `superview` unowned(unsafe); the chain is only read here.
      var view = unsafe superview
      while let current = view {
        if let scroller = current as? any MessageTextKeyScrolling { return scroller }
        view = unsafe current.superview
      }
      return nil
    }

    override func mouseDown(with event: NSEvent) {
      // A click selects here, so this view takes the keyboard first, as a text field does.
      if let window = unsafe window, window.firstResponder !== self {
        window.makeFirstResponder(self)
      }
      endDragSelection()
      let drag = TranscriptDragSelection(origin: self, event: event)
      dragSelection = drag
      trackingSelection = drag
      super.mouseDown(with: event)
      // AppKit consumes the drag and mouse-up in its native text tracking loop.
      if let released = NSApp.currentEvent, released.type == .leftMouseUp,
        released.timestamp >= event.timestamp, let drag
      {
        drag.finish(with: released, originalSelection: dragSelection === drag)
        if unsafe window?.firstResponder !== self { dragSelection = nil }
        NotificationCenter.default.post(
          name: NSTextView.didChangeSelectionNotification,
          object: unsafe drag.watcher?.window?.firstResponder)
      }
      trackingSelection = nil
      if drag?.text.isEmpty != false { dragSelection = nil }
    }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      // One area that follows the visible rect, so scrolling rebuilds nothing.
      guard pointerArea == nil else { return }
      let area = NSTrackingArea(
        rect: .zero,
        options: [
          .mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeInKeyWindow, .inVisibleRect,
        ],
        owner: self)
      addTrackingArea(area)
      pointerArea = area
    }

    override func mouseMoved(with event: NSEvent) {
      super.mouseMoved(with: event)
      pointerMoved(to: event.locationInWindow)
    }

    override func mouseExited(with event: NSEvent) {
      super.mouseExited(with: event)
      pointerMoved(to: event.locationInWindow)
    }

    override func cursorUpdate(with event: NSEvent) {
      if isOverLink(event.locationInWindow) {
        isOverLinkNow = true
        NSCursor.pointingHand.set()
      } else {
        super.cursorUpdate(with: event)
      }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
      super.viewWillMove(toWindow: newWindow)
      if newWindow == nil { endDragSelection() }
      if newWindow == nil, isOverLinkNow {
        isOverLinkNow = false
        NSCursor.arrow.set()
      }
    }

    /// The hand over a link this view shows, as ``LinkPointerAreas`` shows it over a `Text`:
    /// put back as each turn ends while the pointer rests there, then the I-beam over the text
    /// or the arrow off it.
    private func pointerMoved(to location: NSPoint) {
      if isOverLink(location) {
        isOverLinkNow = true
        if NSCursor.current != NSCursor.pointingHand { NSCursor.pointingHand.set() }
      } else if isOverLinkNow {
        isOverLinkNow = false
        (isOwnText(at: location) ? NSCursor.iBeam : NSCursor.arrow).set()
      }
    }

    private func turnEnded() {
      guard let location = unsafe turns.restingLocation(in: window, given: pointerLocation)
      else { return }
      pointerMoved(to: location)
    }

    /// Whether a link is under `location`, in the window's coordinates, and nothing covers it.
    func isOverLink(_ location: NSPoint) -> Bool {
      linkAt?(convert(location, from: nil)) != nil && isOwnText(at: location)
    }

    /// Whether a click at `location`, in the window's coordinates, would reach this text.
    private func isOwnText(at location: NSPoint) -> Bool {
      // AppKit declares `window` and `superview` unowned(unsafe); both are only read here.
      guard let content = unsafe window?.contentView else { return false }
      let hit = unsafe content.hitTest(content.superview?.convert(location, from: nil) ?? location)
      return hit.map { $0 === self || $0.isDescendant(of: self) } ?? false
    }

    /// Sets the view up to show message text: read-only and selectable, transparent, with no
    /// insets, links in `palette`'s color, and find left to the window.
    func configureForMessage(palette: MessageTextPalette) {
      isEditable = false
      isSelectable = true
      isRichText = true
      importsGraphics = false
      drawsBackground = false
      textContainerInset = .zero
      isVerticallyResizable = false
      isHorizontallyResizable = false
      // Find stays the window's: one message's own find bar or panel would search only it.
      usesFindBar = false
      usesFindPanel = false
      isIncrementalSearchingEnabled = false
      displaysLinkToolTips = false
      // Markdown supplies the links. Automatic checks start the spell checker during scrolling.
      enabledTextCheckingTypes = 0
      linkTextAttributes = [
        .foregroundColor: palette.link,
        .underlineStyle: NSUnderlineStyle.single.rawValue,
        .cursor: NSCursor.pointingHand,
      ]
    }
  }
#endif
