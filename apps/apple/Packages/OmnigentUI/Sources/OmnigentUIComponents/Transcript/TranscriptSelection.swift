#if os(macOS)
  import AppKit
  import OmnigentPlatform

  private typealias Watcher = SelectionWatcher.WatcherView
  private typealias KitView = MessageTextKitView
  private typealias QuoteHist = TranscriptQuoteHistory
  @MainActor final class TranscriptDragSelection {
    private weak var origin: KitView?
    private weak var document: NSView?
    private(set) weak var watcher: SelectionWatcher.WatcherView?
    private weak var table: TranscriptTableNSView?
    private let (anchor, session): (Int, String?)
    private var (selected, marks) = ([:] as [ObjectIdentifier: EditorSelection], [] as [NSView])
    private(set) var (text, rect) = ("", CGRect.null)
    private var (lastPoint, isSelecting, history) = (nil as CGPoint?, false, nil as QuoteHist?)
    init?(origin: MessageTextKitView, event: NSEvent) {
      let mods: NSEvent.ModifierFlags = [.shift, .option, .command, .control]
      guard event.clickCount == 1, event.modifierFlags.isDisjoint(with: mods),
        let doc = origin.enclosingScrollView?.documentView,
        let watch = Watcher.containing(origin, at: event.locationInWindow)
      else { return nil }
      let tbl = doc as? TranscriptTableNSView
      (watcher, self.origin, document, table) = (watch, origin, doc, tbl)
      anchor = Self.insertion(in: origin, at: event.locationInWindow)
      session = tbl?.owner?.sessionID
    }
    func extend(with event: NSEvent) {
      guard !isSelecting else { return }
      isSelecting = true
      defer { isSelecting = false }
      guard table?.owner?.sessionID == session else {
        clear()
        return
      }
      let pos = event.locationInWindow
      if let history, let origin, let win = unsafe table?.window, event.window === win,
        event.type == .leftMouseDragged, inPane(pos, window: win),
        let end = history.visibleEnd(at: pos)
      {
        highlight(end, event: event, origin: origin)
        return
      }
      guard let origin, let document, let win = unsafe origin.window, event.window === win,
        event.type == .leftMouseUp || pos != lastPoint,
        [.leftMouseDragged, .leftMouseUp].contains(event.type)
      else { return }
      lastPoint = pos
      guard !origin.bounds.contains(origin.convert(pos, from: nil)) else {
        if !text.isEmpty { clear() }
        return
      }
      if let watcher, watcher.bounds.contains(watcher.convert(pos, from: nil)),
        let content = win.contentView,
        let hit = content.hitTest(unsafe content.superview?.convert(pos, from: nil) ?? pos),
        hit.isDescendant(of: document), let clip = origin.enclosingScrollView?.contentView,
        clip.bounds.intersects(origin.convert(origin.bounds, to: clip))
      {
        let pieces = Self.pieces(in: document)
        if let first = pieces.firstIndex(where: { $0.contains(origin) }),
          let last = pieces.firstIndex(where: { $0.contains(hit) }), first != last
        {
          select(pieces, from: first, to: last, event: event, origin: origin)
          return
        }
      }
      clear()
    }
    static func pieces(in document: NSView) -> [Piece] {
      var list: [Piece] = []
      collect(in: document, into: &list)
      return list.sorted {
        $0.frame.maxY == $1.frame.maxY
          ? $0.frame.minX < $1.frame.minX : $0.frame.maxY > $1.frame.maxY
      }
    }
    private func select(
      _ pieces: [Piece], from first: Int, to last: Int, event: NSEvent, origin: KitView,
      endpoint: CGPoint? = nil
    ) {
      let pos = endpoint ?? event.locationInWindow
      var (removed, prior, parts) = (selected, marks, [] as [String])
      (marks, rect) = ([], .null)
      for idx in max(0, min(first, last))...min(pieces.count - 1, max(first, last)) {
        let (piece, id) = (pieces[idx], ObjectIdentifier(pieces[idx].view))
        let prev = removed.removeValue(forKey: id)
        if let entry = prev.flatMap({ $0.isCurrent ? $0 : nil }) ?? piece.activeEditor() {
          let (editor, len) = (entry.content.textView, entry.content.textView.string.utf16.count)
          let cut =
            idx == first || idx == last
            ? min(len, idx == first ? anchor : Self.insertion(in: editor, at: pos)) : 0
          let rng =
            idx == first || idx == last
            ? (idx == max(first, last) ? nsRange(0, cut) : nsRange(cut, len - cut))
            : nsRange(0, len)
          if editor !== origin || event.type == .leftMouseUp, editor.selectedRange() != rng {
            editor.setSelectedRange(rng)
          }
          if editor !== origin { selected[id] = entry }
          guard rng.length > 0 else { continue }
          parts.append(editor.copiedText(in: rng))
          if let box = Watcher.containerBounds(of: rng, in: editor) {
            let off = editor.textContainerOrigin
            rect = rect.union(editor.convert(box.offsetBy(dx: off.x, dy: off.y), to: nil))
          }
        } else if let shown = piece.displayedText {
          parts.append(shown)
          let tint: NSView =
            if let old = prior.firstIndex(where: { unsafe $0.superview === piece.view }) {
              prior.remove(at: old)
            } else {
              SelectionTint(frame: piece.view.bounds).tabWith {
                $0.autoresizingMask = [.width, .height]
                piece.view.addSubview($0)
              }
            }
          marks.append(tint)
          rect = rect.union(piece.frame)
        }
      }
      for (id, entry) in removed {
        entry.clear()
        selected.removeValue(forKey: id)
      }
      for item in prior { item.removeFromSuperview() }
      text = parts.filter { !$0.isEmpty }.nlJoined
    }
    func clear() {
      for entry in selected.values { entry.clear() }
      for item in marks { item.removeFromSuperview() }
      (selected, marks, rect, text) = ([:], [], .null, "")
    }
    func autoscroll(with event: NSEvent, otherwise native: () -> Bool) -> Bool {
      guard let origin, let table, let ctl = table.owner, let win = unsafe table.window,
        event.window === win, let watcher, unsafe watcher.window === win
      else { return native() }
      guard ctl.sessionID == session else { return false }
      let (view, pos) = (ctl.clipView.convert(ctl.clipView.bounds, to: nil), event.locationInWindow)
      guard pos.x >= view.minX, pos.x < view.maxX, inPane(pos, window: win) else { return false }
      guard pos.y <= view.minY || pos.y >= view.maxY else { return native() }
      if history == nil { history = QuoteHist(controller: ctl, origin: origin, anchor: anchor) }
      guard let history else { return native() }
      history.rememberViewport()
      let delta = pos.y < view.minY ? view.minY - pos.y : view.maxY - pos.y
      let limit = max(1, view.height / 3)
      let moved: Bool
      if abs(delta) > limit {
        let before = ctl.clipView.bounds.minY
        ctl.move(to: before + (delta > 0 ? limit : -limit))
        moved = ctl.clipView.bounds.minY != before
      } else {
        moved = table.autoscroll(with: event)
      }
      if moved {
        table.layoutSubtreeIfNeeded()
        history.rememberViewport()
        if let end = history.visibleEnd(at: pos) { highlight(end, event: event, origin: origin) }
      }
      return moved
    }
    func finish(with event: NSEvent, originalSelection: Bool) {
      defer { history = nil }
      guard let history, history.needsVisibleOwner else {
        if originalSelection { extend(with: event) }
        return
      }
      clear()
      let pos = event.locationInWindow
      guard let table, let win = unsafe table.window, event.window === win, let watcher,
        unsafe watcher.window === win, inPane(pos, window: win),
        let end = history.visibleEnd(at: pos)
      else { return }
      history.rememberViewport()
      let (vis, idx) = (end.pieces, end.index)
      let owner =
        end.piece.document != nil
        ? end.piece
        : (end.down
          ? vis[...idx].last { $0.document != nil } : vis[idx...].first { $0.document != nil })
      guard let owner, let entry = owner.activeEditor() else { return }
      let editor = entry.content.textView
      guard
        let quote = history.text(
          through: end, editor: owner.view === end.piece.view ? editor : nil),
        win.makeFirstResponder(editor)
      else {
        if entry.activated != nil { entry.clear() }
        return
      }
      editor.acceptScrollSelection(self)
      highlight(end, event: event, origin: editor)
      text = quote
      if entry.activated != nil { selected[ObjectIdentifier(owner.view)] = entry }
    }
    private func inPane(_ pos: CGPoint, window: NSWindow) -> Bool {
      Watcher.containing(pos, in: window).map { $0 === watcher } ?? true
    }
    private func highlight(_ end: QuoteHist.End, event: NSEvent, origin: KitView) {
      select(
        end.pieces, from: end.down ? -1 : end.pieces.count, to: end.index, event: event,
        origin: origin, endpoint: end.point)
    }
    struct EditorSelection {
      let content: MessageTextContentView
      let serial: UInt64
      let activated: MessageTextRasterView?
      var isCurrent: Bool { content.document.serial == serial }
      func clear() {
        guard isCurrent else { return }
        content.textView.setSelectedRange(nsRange(0, 0))
        if activated?.live === content { activated?.deactivate() }
      }
    }
    private static func insertion(in editor: KitView, at pos: CGPoint) -> Int {
      let idx = editor.characterIndexForInsertion(at: editor.convert(pos, from: nil))
      return min(idx, editor.string.utf16.count)
    }
    struct Piece {
      let view: NSView
      var frame: CGRect { view.convert(view.bounds, to: nil) }
      func contains(_ target: NSView) -> Bool { target === view || target.isDescendant(of: view) }
      func activeEditor() -> EditorSelection? {
        if let raster = view as? MessageTextRasterView {
          let needsAct = raster.live == nil
          let body = raster.activate()
          return EditorSelection(
            content: body, serial: body.document.serial, activated: needsAct ? raster : nil)
        }
        return (view as? MessageTextContentView).map {
          EditorSelection(content: $0, serial: $0.document.serial, activated: nil)
        }
      }
      var document: AttrStr? {
        (view as? MessageTextRasterView)?.document.text
          ?? (view as? MessageTextContentView)?.document.text
      }
      var plainText: String? {
        document.map { $0.messageCopyText(in: nsRange(0, $0.length)) } ?? displayedText
      }
      var displayedText: String? {
        if let acc = view as? any TranscriptTableAccessorySurface,
          case .collapsedOrigin(_, let preview) = acc.accessory
        {
          return preview
        }
        return (view as? any TranscriptTableBlockSurface)?.markdownTable.map {
          String(MarkdownTableText.tsv($0).dropLast())
        }
      }
    }
    private static func collect(in view: NSView, into out: inout [Piece]) {
      guard !view.isHidden else { return }
      if view is MessageTextRasterView || view is MessageTextContentView
        || view is any TranscriptTableAccessorySurface || view is any TranscriptTableBlockSurface
      {
        out.append(Piece(view: view))
      } else {
        for child in view.subviews { collect(in: child, into: &out) }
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
  struct TranscriptSelection: Equatable {
    var text: String
    var rect: CGRect
  }
  final class TranscriptSelectionPopup: NativeLayoutView {
    private let watcher = Watcher()
    private var selection: TranscriptSelection?
    private var (popup, ctx) = (nil as NativeStack?, TabCtx())
    override init(frame: CGRect) {
      super.init(frame: frame)
      addSubview(watcher)
      watcher.changed = { [weak self] in self?.setSelection($0) }
    }
    func apply(_ ctx: TabCtx, feed: TranscriptScrollFeed) {
      self.ctx = ctx
      feed.selectionMoved = { [weak self] in self?.setSelection(nil) }
      if selection != nil { updateButtons() }
    }
    private func setSelection(_ next: TranscriptSelection?) {
      guard next != selection else { return }
      selection = next
      updateButtons()
    }
    private func updateButtons() {
      let old = popup
      popup = nil
      old?.removeFromSuperview()
      guard let selection, let reply = ctx.conversationActions.replyWithSelection else { return }
      let row = hRow(Gap.extraSmall, insets: .small).card(
        .glass(interactive: true), radius: 18, in: ctx)
      func add(
        _ title: String, _ sym: String, _ id: String, _ act: @escaping @MainActor (String) -> Void
      ) {
        row.append(
          ctx.button(title, symbol: sym, id: id) { [weak self] in
            act(selection.text)
            self?.watcher.clearSelection()
            self?.setSelection(nil)
          })
      }
      add("Reply", "arrowshape.turn.up.left", "selection-reply", reply)
      if let ask = ctx.conversationActions.askInSideChat {
        add("Ask in side chat", "bubble.left.and.bubble.right", "selection-side-chat", ask)
      }
      popup = row
      addSubview(row)
      requestLayout()
    }
    override func arrange(in rect: CGRect) {
      watcher.place(in: rect)
      guard let popup, let sel = selection?.rect else { return }
      let (size, gap) = (popup.contentSizeThatFits(), Gap.small)
      let above = sel.minY - gap - size.height
      let top = min(
        max(gap, above >= 0 ? above : sel.maxY + gap), max(gap, rect.height - size.height - gap))
      let lead = min(max(sel.midX - size.width / 2, gap), max(gap, rect.width - gap - size.width))
      popup.place(x: rect.minX + lead, y: rect.minY + top, width: size.width, height: size.height)
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
      let hit = super.hitTest(point)
      return hit === self ? nil : hit
    }
  }
  enum SelectionWatcher {
    final class WatcherView: NSView {
      var changed: (@MainActor (TranscriptSelection?) -> Void)?
      private static let mounted = NSHashTable<WatcherView>.weakObjects()
      static func containing(_ text: NSTextView, at windowPoint: CGPoint) -> WatcherView? {
        (unsafe text.window).flatMap { containing(windowPoint, in: $0) }
      }
      static func containing(_ point: CGPoint, in window: NSWindow) -> WatcherView? {
        mounted.allObjects.first {
          unsafe $0.window === window && $0.bounds.contains($0.convert(point, from: nil))
        }
      }
      private var (monitor, observer) = (nil as Any?, nil as (any NSObjectProtocol)?)
      override var isFlipped: Bool { true }
      override func hitTest(_ point: NSPoint) -> NSView? { nil }
      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stop()
        guard unsafe window != nil else { return }
        Self.mounted.add(self)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .keyUp]) {
          [weak self] event in
          if let self, unsafe event.window === self.window {
            Task { @MainActor [weak self] in self?.refresh() }
          }
          return event
        }
        observer = NotificationCenter.default.addObserver(
          forName: NSTextView.didChangeSelectionNotification, object: nil, queue: .main
        ) { [weak self] note in
          let sender = note.object.map { ObjectIdentifier($0 as AnyObject) }
          MainActor.assumeIsolated {
            guard let self, let win = unsafe self.window, let resp = win.firstResponder,
              ObjectIdentifier(resp) == sender
            else { return }
            if let text = resp as? KitView, let event = NSApp.currentEvent,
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
        if let observer { NotificationCenter.default.removeObserver(observer) }
        (monitor, observer) = (nil, nil)
      }
      func clearSelection() {
        if let win = unsafe window, selectionEditor(in: win) != nil { win.makeFirstResponder(nil) }
        changed?(nil)
      }
      private func selectionEditor(in win: NSWindow) -> NSTextView? {
        guard let txt = win.firstResponder as? NSTextView, !txt.isEditable else { return nil }
        if txt is KitView { return txt }
        return txt.isFieldEditor && (txt.delegate as? NSTextField)?.isEditable == false ? txt : nil
      }
      private func refresh() {
        guard let win = unsafe window, let txt = selectionEditor(in: win) else {
          changed?(nil)
          return
        }
        if let cross = (txt as? KitView)?.dragSelection, !cross.text.isEmpty, !cross.rect.isNull {
          let box = convert(cross.rect, from: nil).intersection(bounds)
          let quote = cross.text.trimmed
          changed?(
            cross.watcher === self && !box.isEmpty && !quote.isEmpty
              ? TranscriptSelection(text: quote, rect: box) : nil)
          return
        }
        let rng = txt.selectedRange()
        let picked =
          (txt as? KitView)?.copiedText(in: rng)
          ?? Range(rng, in: txt.string).map { String(txt.string[$0]) }
        if let text = picked?.trimmed, !text.isEmpty, let box = bounds(of: rng, in: txt),
          bounds.intersects(box)
        {
          changed?(TranscriptSelection(text: text, rect: box))
        } else {
          changed?(nil)
        }
      }
      func bounds(of range: NSRange, in editor: NSTextView) -> CGRect? {
        guard let box = Self.containerBounds(of: range, in: editor) else { return nil }
        let org = editor.textContainerOrigin
        return convert(editor.convert(box.offsetBy(dx: org.x, dy: org.y), to: nil), from: nil)
      }
      static func containerBounds(of range: NSRange, in editor: NSTextView) -> CGRect? {
        if let layout = editor.textLayoutManager {
          guard let content = layout.textContentManager,
            let start = content.location(content.documentRange.location, offsetBy: range.location),
            let end = content.location(start, offsetBy: range.length),
            let textRange = NSTextRange(location: start, end: end)
          else { return nil }
          layout.ensureLayout(for: textRange)
          var union: CGRect?
          layout.enumerateTextSegments(in: textRange, type: .selection) { _, frame, _, _ in
            union = union?.union(frame) ?? frame
            return true
          }
          return union
        }
        guard let layout = unsafe editor.layoutManager, let box = unsafe editor.textContainer else {
          return nil
        }
        let glyphs = unsafe layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        return layout.boundingRect(forGlyphRange: glyphs, in: box)
      }
    }
  }
#endif
