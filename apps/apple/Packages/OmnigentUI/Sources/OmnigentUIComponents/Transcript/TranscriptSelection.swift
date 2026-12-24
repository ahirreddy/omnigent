#if os(macOS)
  import AppKit
  import OmnigentPlatform

  /// A drag that starts in native message text and ends in a different run of the same transcript.
  @MainActor
  final class TranscriptDragSelection {
    private weak var origin: MessageTextKitView?
    private weak var document: NSView?
    private(set) weak var watcher: SelectionWatcher.WatcherView?
    private let anchor: Int
    private var selected: [ObjectIdentifier: EditorSelection] = [:]
    private var highlights: [NSView] = []
    private(set) var text = ""
    private(set) var rect = CGRect.null
    private var lastPoint: CGPoint?
    private var isSelecting = false
    private var history: TranscriptQuoteHistory?
    private weak var table: TranscriptTableNSView?
    private let session: String?

    init?(origin: MessageTextKitView, event: NSEvent) {
      guard event.clickCount == 1,
        event.modifierFlags.isDisjoint(with: [.shift, .option, .command, .control]),
        let document = origin.enclosingScrollView?.documentView,
        let watcher = SelectionWatcher.WatcherView.containing(origin, at: event.locationInWindow)
      else { return nil }
      self.watcher = watcher
      self.origin = origin
      self.document = document
      table = document as? TranscriptTableNSView
      session = table?.owner?.sessionID
      anchor = Self.insertion(in: origin, at: event.locationInWindow)
    }

    /// Called by AppKit's native selection tracking and once more with its final mouse-up.
    func extend(with event: NSEvent) {
      guard !isSelecting else { return }
      isSelecting = true
      defer { isSelecting = false }
      guard table?.owner?.sessionID == session else {
        clear()
        return
      }
      if let history, let origin, let window = unsafe table?.window, event.window === window,
        event.type == .leftMouseDragged,
        isInOwnPane(event.locationInWindow, window: window),
        let end = history.visibleEnd(at: event.locationInWindow)
      {
        highlight(end, event: event, origin: origin)
        return
      }
      guard let origin, let document, let window = unsafe origin.window,
        event.window === window, event.type == .leftMouseUp || event.locationInWindow != lastPoint,
        [.leftMouseDragged, .leftMouseUp].contains(event.type)
      else { return }
      let point = event.locationInWindow
      lastPoint = point
      guard !origin.bounds.contains(origin.convert(point, from: nil)) else {
        if !text.isEmpty { clear() }
        return
      }
      guard let watcher, watcher.bounds.contains(watcher.convert(point, from: nil)),
        let content = window.contentView,
        let hit = content.hitTest(unsafe content.superview?.convert(point, from: nil) ?? point),
        hit.isDescendant(of: document),
        let viewport = origin.enclosingScrollView?.contentView,
        viewport.bounds.intersects(origin.convert(origin.bounds, to: viewport))
      else {
        clear()
        return
      }
      let pieces = Self.pieces(in: document)
      guard let first = pieces.firstIndex(where: { $0.contains(origin) }),
        let last = pieces.firstIndex(where: { $0.contains(hit) }), first != last
      else {
        clear()
        return
      }
      select(pieces, from: first, to: last, event: event, origin: origin)
    }

    static func pieces(in document: NSView) -> [Piece] {
      var pieces: [Piece] = []
      collect(in: document, into: &pieces)
      pieces.sort {
        let lhs = $0.frame
        let rhs = $1.frame
        return lhs.maxY == rhs.maxY ? lhs.minX < rhs.minX : lhs.maxY > rhs.maxY
      }
      return pieces
    }

    private func select(
      _ pieces: [Piece], from first: Int, to last: Int, event: NSEvent, origin: MessageTextKitView,
      endpoint: CGPoint? = nil
    ) {
      let point = endpoint ?? event.locationInWindow
      var removed = selected
      var priorHighlights = highlights
      highlights = []
      rect = .null
      var fragments: [String] = []
      for index in max(0, min(first, last))...min(pieces.count - 1, max(first, last)) {
        let piece = pieces[index]
        let id = ObjectIdentifier(piece.view)
        let previous = removed.removeValue(forKey: id)
        if let entry = previous.flatMap({ $0.isCurrent ? $0 : nil }) ?? piece.activeEditor() {
          let editor = entry.content.textView
          let range = selectedRange(in: editor, at: index, from: first, to: last, point: point)
          // The native tracking loop owns the origin's selection until mouse-up.
          if editor !== origin || event.type == .leftMouseUp, editor.selectedRange() != range {
            editor.setSelectedRange(range)
          }
          if editor !== origin { selected[id] = entry }
          guard range.length > 0 else { continue }
          fragments.append(editor.copiedText(in: range))
          if let bounds = SelectionWatcher.WatcherView.containerBounds(of: range, in: editor) {
            let inset = editor.textContainerOrigin
            rect = rect.union(editor.convert(bounds.offsetBy(dx: inset.x, dy: inset.y), to: nil))
          }
        } else if let text = piece.displayedText {
          fragments.append(text)
          let tint: NSView
          if let old = priorHighlights.firstIndex(where: { unsafe $0.superview === piece.view }) {
            tint = priorHighlights.remove(at: old)
          } else {
            tint = SelectionTint(frame: piece.view.bounds)
            tint.autoresizingMask = [.width, .height]
            piece.view.addSubview(tint)
          }
          highlights.append(tint)
          rect = rect.union(piece.frame)
        }
      }
      for (id, entry) in removed {
        entry.clear()
        selected.removeValue(forKey: id)
      }
      for highlight in priorHighlights { highlight.removeFromSuperview() }
      text = fragments.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    private func selectedRange(
      in editor: MessageTextKitView, at index: Int, from first: Int, to last: Int, point: CGPoint
    ) -> NSRange {
      let length = editor.string.utf16.count
      guard index == first || index == last else { return NSRange(location: 0, length: length) }
      let position = min(length, index == first ? anchor : Self.insertion(in: editor, at: point))
      if index == max(first, last) { return NSRange(location: 0, length: position) }
      return NSRange(location: position, length: length - position)
    }

    func clear() {
      for entry in selected.values { entry.clear() }
      selected.removeAll()
      for highlight in highlights { highlight.removeFromSuperview() }
      highlights.removeAll()
      rect = .null
      text = ""
    }

    struct EditorSelection {
      let content: MessageTextContentView
      let serial: UInt64
      let activated: MessageTextRasterView?

      var isCurrent: Bool { content.document.serial == serial }

      func clear() {
        guard isCurrent else { return }
        content.textView.setSelectedRange(NSRange(location: 0, length: 0))
        if activated?.live === content { activated?.deactivate() }
      }
    }

    private static func insertion(in editor: MessageTextKitView, at point: CGPoint) -> Int {
      min(
        editor.characterIndexForInsertion(at: editor.convert(point, from: nil)),
        editor.string.utf16.count)
    }

    struct Piece {
      let view: NSView
      var frame: CGRect { view.convert(view.bounds, to: nil) }
      func contains(_ target: NSView) -> Bool { target === view || target.isDescendant(of: view) }

      func activeEditor() -> EditorSelection? {
        if let raster = view as? MessageTextRasterView {
          let needsActivation = raster.live == nil
          let content = raster.activate()
          return EditorSelection(
            content: content, serial: content.document.serial,
            activated: needsActivation ? raster : nil)
        }
        guard let content = view as? MessageTextContentView else { return nil }
        return EditorSelection(content: content, serial: content.document.serial, activated: nil)
      }

      var document: NSAttributedString? {
        if let raster = view as? MessageTextRasterView { return raster.document.text }
        return (view as? MessageTextContentView)?.document.text
      }

      var plainText: String? {
        if let document {
          return document.messageCopyText(in: NSRange(location: 0, length: document.length))
        }
        return displayedText
      }

      var displayedText: String? {
        if let accessory = view as? any TranscriptTableAccessorySurface,
          case .collapsedOrigin(_, let preview) = accessory.accessory
        {
          return preview
        }
        if let table = (view as? any TranscriptTableBlockSurface)?.markdownTable {
          return String(MarkdownTableText.tsv(table).dropLast())
        }
        return nil
      }
    }

    private static func collect(in view: NSView, into result: inout [Piece]) {
      guard !view.isHidden else { return }
      let piece = Piece(view: view)
      if view is MessageTextRasterView || view is MessageTextContentView
        || view is any TranscriptTableAccessorySurface || view is any TranscriptTableBlockSurface
      {
        result.append(piece)
      } else {
        for child in view.subviews { collect(in: child, into: &result) }
      }
    }

    private final class SelectionTint: NSView {
      override func hitTest(_ point: NSPoint) -> NSView? { nil }
      override func draw(_ dirtyRect: NSRect) {
        NSColor.selectedTextBackgroundColor.withAlphaComponent(0.3).setFill()
        dirtyRect.fill()
      }
    }
  }

  extension TranscriptDragSelection {
    /// AppKit asks the original text view to autoscroll even after its table row has been reused.
    func autoscroll(with event: NSEvent, otherwise native: () -> Bool) -> Bool {
      guard let origin, let table, let controller = table.owner,
        let window = unsafe table.window, event.window === window,
        let watcher, unsafe watcher.window === window
      else { return native() }
      guard controller.sessionID == session else { return false }
      let viewport = controller.clipView.convert(controller.clipView.bounds, to: nil)
      let point = event.locationInWindow
      guard point.x >= viewport.minX, point.x < viewport.maxX, isInOwnPane(point, window: window)
      else { return false }
      guard point.y <= viewport.minY || point.y >= viewport.maxY else { return native() }
      if history == nil {
        history = TranscriptQuoteHistory(controller: controller, origin: origin, anchor: anchor)
      }
      guard let history else { return native() }
      history.rememberViewport()
      let delta = point.y < viewport.minY ? viewport.minY - point.y : viewport.maxY - point.y
      let limit = max(1, viewport.height / 3)
      let moved: Bool
      if abs(delta) > limit {
        // A fast drag still passes through every row it quotes.
        let before = controller.clipView.bounds.minY
        controller.move(to: before + (delta > 0 ? limit : -limit))
        moved = controller.clipView.bounds.minY != before
      } else {
        moved = table.autoscroll(with: event)
      }
      if moved {
        table.layoutSubtreeIfNeeded()
        history.rememberViewport()
        if let end = history.visibleEnd(at: point) {
          highlight(end, event: event, origin: origin)
        }
      }
      return moved
    }

    /// Leaves AppKit's normal selection in place while its originating row remains visible.
    func finish(with event: NSEvent, originalSelection: Bool) {
      defer { history = nil }
      guard let history, history.needsVisibleOwner else {
        if originalSelection { extend(with: event) }
        return
      }
      clear()
      guard let table, let window = unsafe table.window, event.window === window,
        let watcher, unsafe watcher.window === window,
        isInOwnPane(event.locationInWindow, window: window),
        let end = history.visibleEnd(at: event.locationInWindow)
      else { return }
      history.rememberViewport()
      let visible = end.pieces
      let index = end.index
      // A table or folded prompt is quoted as a whole. A nearby text run owns Copy.
      let owner =
        end.piece.document == nil
        ? (end.down
          ? visible[...index].last { $0.document != nil }
          : visible[index...].first { $0.document != nil })
        : end.piece
      guard let owner, let entry = owner.activeEditor() else { return }
      let editor = entry.content.textView
      guard
        let quote = history.text(
          through: end, editor: owner.view === end.piece.view ? editor : nil),
        window.makeFirstResponder(editor)
      else {
        if entry.activated != nil { entry.clear() }
        return
      }
      editor.acceptScrollSelection(self)
      highlight(end, event: event, origin: editor)
      text = quote
      if entry.activated != nil { selected[ObjectIdentifier(owner.view)] = entry }
    }

    private func isInOwnPane(_ point: CGPoint, window: NSWindow) -> Bool {
      guard let pane = SelectionWatcher.WatcherView.containing(point, in: window) else {
        return true
      }
      return pane === watcher
    }

    private func highlight(
      _ end: TranscriptQuoteHistory.End, event: NSEvent, origin: MessageTextKitView
    ) {
      select(
        end.pieces, from: end.down ? -1 : end.pieces.count, to: end.index,
        event: event, origin: origin, endpoint: end.point)
    }

  }

  // MARK: - TranscriptSelectionPopup

  /// Text selected in the transcript, and its bounds in the transcript's coordinates.
  struct TranscriptSelection: Equatable {
    /// The selected text, trimmed.
    var text: String
    /// Where it is.
    var rect: CGRect
  }

  /// The web's selection popup: selecting transcript text shows "Reply", which quotes it in the
  /// composer, and "Ask in side chat" above the selection. Scrolling or clearing the selection
  /// hides it.
  final class TranscriptSelectionPopup: NativeLayoutView {
    private let watcher = SelectionWatcher.WatcherView()
    private var selection: TranscriptSelection?
    private var popup: NativeStack?
    private var context = NativeViewContext()

    override init(frame: CGRect) {
      super.init(frame: frame)
      addSubview(watcher)
      watcher.changed = { [weak self] in self?.setSelection($0) }
    }

    func apply(_ context: NativeViewContext, feed: TranscriptScrollFeed) {
      self.context = context
      feed.selectionMoved = { [weak self] in self?.setSelection(nil) }
      if selection != nil { updateButtons() }
    }

    private func setSelection(_ next: TranscriptSelection?) {
      guard next != selection else { return }
      selection = next
      updateButtons()
    }

    private func updateButtons() {
      popup?.removeFromSuperview()
      popup = nil
      guard let selection, let reply = context.conversationActions.replyWithSelection else {
        return
      }
      let row = NativeStack(
        .horizontal, spacing: Theme.Spacing.extraSmall,
        insets: ContentInsets(Theme.Spacing.small))
      row.backdrop = ThemeBackdrop(.glass(interactive: true), in: context, radius: 18)
      func button(
        _ title: String, symbol: String, id: String, action: @escaping @MainActor (String) -> Void
      ) {
        let control = ContentAction(title, symbol: symbol, in: context) { [weak self] in
          action(selection.text)
          self?.watcher.clearSelection()
          self?.setSelection(nil)
        }
        control.identify(id)
        row.append(control)
      }
      button("Reply", symbol: "arrowshape.turn.up.left", id: "selection-reply", action: reply)
      if let ask = context.conversationActions.askInSideChat {
        button(
          "Ask in side chat", symbol: "bubble.left.and.bubble.right",
          id: "selection-side-chat", action: ask)
      }
      popup = row
      addSubview(row)
      requestLayout()
    }

    override func arrange(in rect: CGRect) {
      watcher.place(in: rect)
      guard let popup, let selection else { return }
      let placement = SelectionPopupPlacement(selection: selection.rect, gap: Theme.Spacing.small)
      popup.place(in: placement.frame(size: popup.contentSizeThatFits(), in: rect))
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
      let hit = super.hitTest(point)
      return hit === self ? nil : hit
    }
  }

  struct SelectionPopupPlacement {
    let selection: CGRect
    let gap: CGFloat
    func frame(size: CGSize, in bounds: CGRect) -> CGRect {
      let above = selection.minY - gap - size.height
      let preferred = above >= 0 ? above : selection.maxY + gap
      let top = min(max(gap, preferred), max(gap, bounds.height - size.height - gap))
      let widest = max(gap, bounds.width - gap - size.width)
      let leading = min(max(selection.midX - size.width / 2, gap), widest)
      return CGRect(origin: CGPoint(x: bounds.minX + leading, y: bounds.minY + top), size: size)
    }
  }

  enum SelectionWatcher {
    final class WatcherView: NSView {
      var changed: (@MainActor (TranscriptSelection?) -> Void)?
      var clearRequest = 0
      private static let mounted = NSHashTable<WatcherView>.weakObjects()

      static func containing(_ text: NSTextView, at windowPoint: CGPoint) -> WatcherView? {
        guard let window = unsafe text.window else { return nil }
        return containing(windowPoint, in: window)
      }

      static func containing(_ point: CGPoint, in window: NSWindow) -> WatcherView? {
        mounted.allObjects.first { watcher in
          unsafe watcher.window === window
            && watcher.bounds.contains(watcher.convert(point, from: nil))
        }
      }

      private var monitor: Any?
      private var selectionObserver: (any NSObjectProtocol)?

      override var isFlipped: Bool { true }

      override func hitTest(_ point: NSPoint) -> NSView? { nil }

      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stop()
        // AppKit declares `window` unowned(unsafe); it is only compared here, never retained.
        guard unsafe window != nil else { return }
        Self.mounted.add(self)
        // A drag selects inside the text view's own tracking loop, which the mouse-down
        // starts and the mouse-up ends, so the selection is read once that event is handled.
        let events: NSEvent.EventTypeMask = [.leftMouseDown, .keyUp]
        monitor = NSEvent.addLocalMonitorForEvents(matching: events) { [weak self] event in
          if let self, unsafe event.window === self.window {
            Task { @MainActor [weak self] in self?.refresh() }
          }
          return event
        }
        // A drag or Shift-click changes the selection inside that tracking loop, which no
        // monitor sees; the field editor's selection change moves the popup with it.
        selectionObserver = NotificationCenter.default.addObserver(
          forName: NSTextView.didChangeSelectionNotification, object: nil, queue: .main
        ) { [weak self] note in
          let sender = note.object.map { ObjectIdentifier($0 as AnyObject) }
          MainActor.assumeIsolated {
            // Only the text view selecting in this window, which `refresh` checks further.
            guard let self, let window = unsafe self.window,
              let responder = window.firstResponder, ObjectIdentifier(responder) == sender
            else { return }
            if let text = responder as? MessageTextKitView, let event = NSApp.currentEvent,
              event.type == .leftMouseDragged
            {
              text.dragSelection?.extend(with: event)
            }
            Task { @MainActor [weak self] in self?.refresh() }
          }
        }
      }

      func stop() {
        Self.mounted.remove(self)
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if let selectionObserver { NotificationCenter.default.removeObserver(selectionObserver) }
        selectionObserver = nil
      }

      /// Ends the selection after the popup acted on it.
      func clearSelection() {
        if let window = unsafe window, selectionEditor(in: window) != nil {
          window.makeFirstResponder(nil)
        }
        changed?(nil)
      }

      /// The selecting text view: a selectable `Text`'s field editor, or a message's own
      /// TextKit 2 view (``MessageTextKitView``).
      private func selectionEditor(in window: NSWindow) -> NSTextView? {
        guard let editor = window.firstResponder as? NSTextView, !editor.isEditable else {
          return nil
        }
        if editor is MessageTextKitView { return editor }
        guard editor.isFieldEditor, let field = editor.delegate as? NSTextField, !field.isEditable
        else { return nil }
        return editor
      }

      private func refresh() {
        guard let window = unsafe window, let editor = selectionEditor(in: window) else {
          changed?(nil)
          return
        }
        if let crossRun = (editor as? MessageTextKitView)?.dragSelection, !crossRun.text.isEmpty,
          !crossRun.rect.isNull
        {
          guard crossRun.watcher === self else {
            changed?(nil)
            return
          }
          let rect = convert(crossRun.rect, from: nil).intersection(bounds)
          let quote = crossRun.text.trimmingCharacters(in: .whitespacesAndNewlines)
          changed?(
            rect.isEmpty || quote.isEmpty ? nil : TranscriptSelection(text: quote, rect: rect))
          return
        }
        let range = editor.selectedRange()
        // A message's own text view leaves its list markers and placeholder lines out.
        let selected =
          (editor as? MessageTextKitView)?.copiedText(in: range)
          ?? Range(range, in: editor.string).map { String(editor.string[$0]) }
        let text = selected?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let text, !text.isEmpty, let rect = bounds(of: range, in: editor) else {
          changed?(nil)
          return
        }
        // Selections elsewhere in the window (the inspector, a sheet) are not the transcript's.
        changed?(bounds.intersects(rect) ? TranscriptSelection(text: text, rect: rect) : nil)
      }

      /// The selected range's bounds in this view's coordinates.
      func bounds(of range: NSRange, in editor: NSTextView) -> CGRect? {
        guard let rect = Self.containerBounds(of: range, in: editor) else { return nil }
        let origin = editor.textContainerOrigin
        return convert(
          editor.convert(rect.offsetBy(dx: origin.x, dy: origin.y), to: nil), from: nil)
      }

      /// The range's bounds in the editor's text container. A TextKit 2 editor's `layoutManager`
      /// would turn the window's field editor into TextKit 1, which drops exact line heights.
      static func containerBounds(of range: NSRange, in editor: NSTextView) -> CGRect? {
        if let layout = editor.textLayoutManager {
          return containerBounds(of: range, in: layout)
        }
        // Both are AppKit `unowned(unsafe)` references the editor keeps alive while it shows.
        guard let layout = unsafe editor.layoutManager, let container = unsafe editor.textContainer
        else {
          return nil
        }
        // No actual range is asked for, so the out-pointer is nil.
        let glyphs = unsafe layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        return layout.boundingRect(forGlyphRange: glyphs, in: container)
      }

      /// The union of TextKit 2's selection segments for `range`; `nil` past the text's end.
      private static func containerBounds(of range: NSRange, in layout: NSTextLayoutManager)
        -> CGRect?
      {
        guard let content = layout.textContentManager,
          let start = content.location(content.documentRange.location, offsetBy: range.location),
          let end = content.location(start, offsetBy: range.length),
          let textRange = NSTextRange(location: start, end: end)
        else {
          return nil
        }
        layout.ensureLayout(for: textRange)
        var union: CGRect?
        layout.enumerateTextSegments(in: textRange, type: .selection) { _, frame, _, _ in
          union = union?.union(frame) ?? frame
          return true
        }
        return union
      }
    }
  }
#endif
