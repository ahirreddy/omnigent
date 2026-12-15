import OmnigentPlatform

#if os(macOS)
  import AppKit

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
