#if os(macOS)
  import AppKit
  import SwiftUI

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
#endif
